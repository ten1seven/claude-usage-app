import Foundation

enum APIError: LocalizedError, Equatable {
    /// The access token expired or was revoked.
    case unauthorized(String?)
    case rateLimited(retryAfter: TimeInterval?)
    case http(Int, String?)
    case decoding(String)

    var errorDescription: String? {
        switch self {
        case .unauthorized(let message): return message ?? "The Claude Code sign-in has expired."
        case .rateLimited: return "Anthropic is rate-limiting usage checks. Trying again shortly."
        case .http(let code, let message): return message.map { "HTTP \(code): \($0)" } ?? "HTTP \(code)"
        case .decoding(let detail): return "Unexpected response: \(detail)"
        }
    }
}

/// The endpoints Claude Code itself uses for `/usage` and `/status`. Undocumented: decoding is lenient.
struct UsageAPI {
    let token: String

    static let base = URL(string: "https://api.anthropic.com/api/oauth/")!

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.httpAdditionalHeaders = ["User-Agent": "ClaudeUsage/0.1 (macOS menu bar)"]
        return URLSession(configuration: config)
    }()

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }()

    func usage() async throws -> OAuthUsage { try await get("usage") }
    func profile() async throws -> OAuthProfile { try await get("profile") }

    func raw(_ path: String) async throws -> Data {
        var request = URLRequest(url: Self.base.appendingPathComponent(path))
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await Self.session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let message = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])
                .flatMap { ($0["error"] as? [String: Any])?["message"] as? String }
            switch status {
            case 401, 403: throw APIError.unauthorized(message)
            case 429:
                let retry = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "retry-after").flatMap(TimeInterval.init)
                throw APIError.rateLimited(retryAfter: retry)
            default: throw APIError.http(status, message)
            }
        }
        return data
    }

    private func get<T: Decodable>(_ path: String) async throws -> T {
        let data = try await raw(path)
        do {
            return try Self.decoder.decode(T.self, from: data)
        } catch {
            throw APIError.decoding(String(describing: error).prefix(200).description)
        }
    }
}

/// status.claude.com (Atlassian Statuspage).
enum StatusAPI {
    static let page = URL(string: "https://status.claude.com")!

    static func summary() async throws -> StatusPageSummary {
        let url = URL(string: "https://status.claude.com/api/v2/summary.json")!
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 15
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw APIError.http((response as? HTTPURLResponse)?.statusCode ?? 0, nil)
        }
        return try UsageAPI.decoder.decode(StatusPageSummary.self, from: data)
    }
}
