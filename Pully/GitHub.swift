import Foundation

struct GitHubRepo: Decodable, Identifiable, Hashable {
    let fullName: String
    let cloneUrl: String
    let defaultBranch: String
    let htmlUrl: String

    var id: String { fullName }
}

struct PullRequest: Decodable {
    let number: Int
    let state: String          // "open" or "closed"
    let htmlUrl: String
    let mergedAt: String?

    var isOpen: Bool { state == "open" }
    var isMerged: Bool { mergedAt != nil }
}

/// Minimal GitHub REST client: just what Pully needs.
enum GitHub {
    private static let api = URL(string: "https://api.github.com")!

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }

    // MARK: Token

    enum TokenSource { case keychain, githubCLI, none }

    /// The token saved in Settings wins; otherwise fall back to the GitHub CLI's login.
    static func token() async throws -> String {
        if let saved = Keychain.read(), !saved.isEmpty { return saved }
        if let token = await cliToken() { return token }
        throw PullyError.noToken
    }

    static func tokenSource() async -> TokenSource {
        if let saved = Keychain.read(), !saved.isEmpty { return .keychain }
        if await cliToken() != nil { return .githubCLI }
        return .none
    }

    private static func cliToken() async -> String? {
        guard let gh = Shell.find("gh"),
              let result = try? await Shell.run(gh, ["auth", "token", "--hostname", "github.com"]),
              result.status == 0 else { return nil }
        let token = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return token.isEmpty ? nil : token
    }

    // MARK: Requests

    private static func send(_ method: String,
                             _ path: String,
                             query: [URLQueryItem] = [],
                             body: [String: Any]? = nil) async throws -> (Data, HTTPURLResponse) {
        var components = URLComponents(url: api.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query }

        var request = URLRequest(url: components.url!)
        request.httpMethod = method
        request.setValue("Bearer \(try await token())", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("Pully", forHTTPHeaderField: "User-Agent")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw PullyError.api("No response.") }
        guard (200..<300).contains(http.statusCode) else {
            throw PullyError.api(errorMessage(data) ?? "HTTP \(http.statusCode)")
        }
        return (data, http)
    }

    private static func errorMessage(_ data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        var parts: [String] = []
        if let message = json["message"] as? String { parts.append(message) }
        if let errors = json["errors"] as? [[String: Any]] {
            parts += errors.compactMap { $0["message"] as? String }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    private static func get<T: Decodable>(_ path: String, query: [URLQueryItem] = []) async throws -> T {
        let (data, _) = try await send("GET", path, query: query)
        return try decoder.decode(T.self, from: data)
    }

    // MARK: Endpoints

    /// Every repository the user owns, collaborates on, or can reach through an organization.
    static func listRepositories() async throws -> [GitHubRepo] {
        var all: [GitHubRepo] = []
        var page = 1
        while true {
            let batch: [GitHubRepo] = try await get("user/repos", query: [
                URLQueryItem(name: "per_page", value: "100"),
                URLQueryItem(name: "page", value: String(page)),
                URLQueryItem(name: "affiliation", value: "owner,collaborator,organization_member"),
                URLQueryItem(name: "sort", value: "full_name"),
            ])
            all += batch
            if batch.count < 100 || page >= 50 { break }
            page += 1
        }
        return all.sorted { $0.fullName.localizedCaseInsensitiveCompare($1.fullName) == .orderedAscending }
    }

    /// The most recent pull request (open or closed) whose head is `branch` in `repo`.
    static func pullRequest(repo: String, branch: String) async throws -> PullRequest? {
        let owner = repo.split(separator: "/").first.map(String.init) ?? ""
        let prs: [PullRequest] = try await get("repos/\(repo)/pulls", query: [
            URLQueryItem(name: "head", value: "\(owner):\(branch)"),
            URLQueryItem(name: "state", value: "all"),
        ])
        return prs.first
    }

    static func createPullRequest(repo: String, head: String, base: String,
                                  title: String, body: String) async throws -> PullRequest {
        let (data, _) = try await send("POST", "repos/\(repo)/pulls", body: [
            "head": head, "base": base, "title": title, "body": body,
        ])
        return try decoder.decode(PullRequest.self, from: data)
    }

    static func mergePullRequest(repo: String, number: Int, title: String) async throws {
        _ = try await send("PUT", "repos/\(repo)/pulls/\(number)/merge", body: [
            "merge_method": "squash",
            "commit_title": "\(title) (#\(number))",
        ])
    }

    static func deleteBranch(repo: String, branch: String) async throws {
        _ = try await send("DELETE", "repos/\(repo)/git/refs/heads/\(branch)")
    }
}
