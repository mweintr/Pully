import Foundation

struct ShellResult {
    let status: Int32
    let stdout: String
    let stderr: String

    var combinedOutput: String {
        [stdout, stderr]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }
}

enum Shell {
    /// Apps launched from Finder get a minimal PATH, so add the usual Homebrew locations.
    static let searchPath = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

    static func find(_ tool: String) -> String? {
        searchPath.split(separator: ":")
            .map { "\($0)/\(tool)" }
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Runs a program off the main thread and collects its output.
    static func run(_ executable: String,
                    _ arguments: [String],
                    in directory: URL? = nil,
                    environment extra: [String: String] = [:]) async throws -> ShellResult {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executable)
                process.arguments = arguments
                if let directory { process.currentDirectoryURL = directory }

                var env = ProcessInfo.processInfo.environment
                env["PATH"] = searchPath + ":" + (env["PATH"] ?? "")
                env["GIT_TERMINAL_PROMPT"] = "0"      // never hang waiting for a password
                env["GIT_MERGE_AUTOEDIT"] = "no"      // never open an editor for merge messages
                if env["GIT_SSH_COMMAND"] == nil {
                    env["GIT_SSH_COMMAND"] = "ssh -o BatchMode=yes"
                }
                if env["LANG"] == nil { env["LANG"] = "en_US.UTF-8" }
                for (key, value) in extra { env[key] = value }
                process.environment = env

                let outPipe = Pipe()
                let errPipe = Pipe()
                process.standardOutput = outPipe
                process.standardError = errPipe
                process.standardInput = FileHandle.nullDevice

                do {
                    try process.run()
                } catch {
                    continuation.resume(throwing: error)
                    return
                }

                // Drain stderr on another thread so a full pipe can't deadlock us.
                var errData = Data()
                let group = DispatchGroup()
                group.enter()
                DispatchQueue.global().async {
                    errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                    group.leave()
                }
                let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                group.wait()
                process.waitUntilExit()

                continuation.resume(returning: ShellResult(
                    status: process.terminationStatus,
                    stdout: String(decoding: outData, as: UTF8.self),
                    stderr: String(decoding: errData, as: UTF8.self)))
            }
        }
    }
}

/// A thin wrapper around the git command line, bound to one working copy.
struct Git {
    let directory: URL

    static var executable: String { Shell.find("git") ?? "/usr/bin/git" }

    /// Runs git and returns stdout with trailing newlines removed. Throws on a non-zero exit.
    @discardableResult
    func run(_ arguments: [String], environment: [String: String] = [:]) async throws -> String {
        let result = try await Shell.run(Git.executable, arguments, in: directory, environment: environment)
        guard result.status == 0 else {
            throw PullyError.git(command: "git " + arguments.joined(separator: " "),
                                 output: result.combinedOutput)
        }
        return result.stdout.trimmingCharacters(in: .newlines)
    }

    /// Runs a git command that talks to GitHub. When Pully has a token, git is handed a
    /// one-off credential helper that supplies it, so HTTPS remotes work without any
    /// other setup. SSH remotes ignore it and use the user's keys as usual.
    @discardableResult
    func network(_ arguments: [String]) async throws -> String {
        guard let token = try? await GitHub.token() else {
            return try await run(arguments)
        }
        let helper = #"!f() { test "$1" = get && echo username=x-access-token && echo "password=$PULLY_TOKEN"; }; f"#
        return try await run(["-c", "credential.https://github.com.helper=",
                              "-c", "credential.https://github.com.helper=\(helper)"] + arguments,
                             environment: ["PULLY_TOKEN": token])
    }

    func currentBranch() async throws -> String {
        try await run(["rev-parse", "--abbrev-ref", "HEAD"])
    }

    func head() async throws -> String {
        try await run(["rev-parse", "HEAD"])
    }

    /// Lines of `git status --porcelain`, one per changed path.
    func changes() async throws -> [String] {
        try await run(["status", "--porcelain"])
            .split(separator: "\n")
            .map(String.init)
    }

    func isDirty() async throws -> Bool {
        !(try await changes()).isEmpty
    }

    func remoteURL() async throws -> String {
        try await run(["remote", "get-url", "origin"])
    }
}

enum PullyError: LocalizedError {
    case notConfigured
    case notARepository(String)
    case noToken
    case git(command: String, output: String)
    case api(String)
    case stashConflict(String)
    case wrongBranch(current: String, base: String)

    var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "Choose a repository and its local folder in Pully's Settings first."
        case .notARepository(let path):
            return "\(path) isn't a git repository. Pick the folder of your local clone in Settings."
        case .noToken:
            return "Pully needs GitHub access. Add a personal access token in Settings, or sign in with the GitHub CLI (gh auth login)."
        case .git(let command, let output):
            return "\(command) failed.\n\n\(output)"
        case .api(let message):
            return "GitHub said: \(message)"
        case .wrongBranch(let current, let base):
            return "Pully pushes from \(base), but this folder is on \(current). Choose Pull to get back to \(base), or switch branches in Terminal."
        case .stashConflict(let output):
            return "Your uncommitted changes couldn't be reapplied cleanly. They're saved in `git stash`; resolve them in Terminal.\n\n\(output)"
        }
    }
}
