import AppKit

/// The Pull and Push workflows. Each returns a short summary for the menu and a
/// notification, or nil if the user cancelled.
enum Operations {
    private struct Context {
        let repo: String
        let git: Git
        let base: String
    }

    private static func context() throws -> Context {
        guard Prefs.isConfigured else { throw PullyError.notConfigured }
        let path = (Prefs.localPath as NSString).expandingTildeInPath
        guard FileManager.default.fileExists(atPath: (path as NSString).appendingPathComponent(".git")) else {
            throw PullyError.notARepository(path)
        }
        return Context(repo: Prefs.repo, git: Git(directory: URL(fileURLWithPath: path)), base: Prefs.baseBranch)
    }

    // MARK: Pull

    static func pull() async throws -> String? {
        let ctx = try context()
        let git = ctx.git
        let before = try await git.head()

        try await git.network(["fetch", "--prune", "origin"])
        let current = try await git.currentBranch()

        if current == ctx.base {
            try await git.network(["pull", "--ff-only", "--autostash", "origin", ctx.base])
            return try await summary(git: git, since: before, branch: ctx.base)
        }

        if current.hasPrefix(Prefs.branchPrefix) {
            let pr = try await GitHub.pullRequest(repo: ctx.repo, branch: current)
            if let pr, pr.isOpen {
                // The pull request is still under way: bring the latest base into it.
                try await git.run(["merge", "--autostash", "--no-edit", "origin/\(ctx.base)"])
                return "Still on \(current) (pull request #\(pr.number) is open). Merged the latest \(ctx.base) into it."
            }
            // The pull request was merged or closed, so go home to the base branch.
            try await returnToBase(git: git, base: ctx.base, leaving: current)
            let lead = pr.map { $0.isMerged ? "Pull request #\($0.number) was merged. " : "Pull request #\($0.number) was closed. " } ?? ""
            let status = try await summary(git: git, since: before, branch: ctx.base)
            return lead + status
        }

        // Some other branch of the user's own: an ordinary pull.
        try await git.network(["pull", "--autostash"])
        return try await summary(git: git, since: before, branch: current)
    }

    private static func summary(git: Git, since before: String, branch: String) async throws -> String {
        let after = try await git.head()
        if after == before { return "\(branch) is already up to date." }
        let count = (try? await git.run(["rev-list", "--count", "\(before)..\(after)"])) ?? ""
        if let n = Int(count), n > 0 {
            return "Pulled \(n) new commit\(n == 1 ? "" : "s") into \(branch)."
        }
        return "\(branch) is now up to date."
    }

    /// Switches back to the base branch, brings it up to date, carries over any
    /// uncommitted edits, and removes the finished Pully branch.
    private static func returnToBase(git: Git, base: String, leaving branch: String) async throws {
        let dirty = try await git.isDirty()
        if dirty {
            try await git.run(["stash", "push", "--include-untracked", "-m", "Pully: edits carried from \(branch)"])
        }
        try await git.run(["switch", base])
        try await git.network(["pull", "--ff-only", "origin", base])
        if dirty {
            do {
                try await git.run(["stash", "pop"])
            } catch PullyError.git(_, let output) {
                throw PullyError.stashConflict(output)
            }
        }
        _ = try? await git.run(["branch", "-D", branch])
    }

    // MARK: Push

    static func push() async throws -> String? {
        let ctx = try context()
        let git = ctx.git

        let changes = try await git.changes()
        guard !changes.isEmpty else { return "Nothing to push: no files have changed." }

        guard let message = await Dialogs.askForCommitMessage(changes: changes) else { return nil }
        let title = message.split(separator: "\n").first.map(String.init) ?? message

        // Reuse a Pully branch whose pull request is still open; otherwise start fresh from base.
        var current = try await git.currentBranch()
        var openPR: PullRequest?
        if current.hasPrefix(Prefs.branchPrefix) {
            let pr = try await GitHub.pullRequest(repo: ctx.repo, branch: current)
            if let pr, pr.isOpen {
                openPR = pr
            } else {
                try await returnToBase(git: git, base: ctx.base, leaving: current)
                current = ctx.base
            }
        }

        let branch: String
        if openPR != nil {
            branch = current
        } else {
            branch = newBranchName()
            try await git.run(["switch", "-c", branch])
        }

        try await git.run(["add", "--all"])
        try await git.run(["commit", "-m", message])
        try await git.network(["push", "--set-upstream", "origin", branch])

        let pr: PullRequest
        if let openPR {
            pr = openPR
        } else {
            pr = try await GitHub.createPullRequest(
                repo: ctx.repo, head: branch, base: ctx.base, title: title,
                body: "Pushed with Pully from \(computerName).")
        }

        if Prefs.autoMerge {
            do {
                try await GitHub.mergePullRequest(repo: ctx.repo, number: pr.number, title: title)
            } catch {
                await open(pr.htmlUrl)
                throw PullyError.api("Pull request #\(pr.number) was created but couldn't be merged. \(error.localizedDescription)")
            }
            try? await GitHub.deleteBranch(repo: ctx.repo, branch: branch)
            try await git.run(["switch", ctx.base])
            try await git.network(["pull", "--ff-only", "origin", ctx.base])
            _ = try? await git.run(["branch", "-D", branch])
            _ = try? await git.network(["fetch", "--prune", "origin"])
            return "Pushed and merged pull request #\(pr.number) into \(ctx.base)."
        }

        if Prefs.openPRInBrowser { await open(pr.htmlUrl) }
        return openPR != nil
            ? "Added your changes to pull request #\(pr.number)."
            : "Opened pull request #\(pr.number) into \(ctx.base)."
    }

    // MARK: Helpers

    static var computerName: String {
        Host.current().localizedName ?? "Mac"
    }

    private static func newBranchName() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let host = computerName.lowercased()
            .replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return Prefs.branchPrefix + (host.isEmpty ? "" : host + "-") + formatter.string(from: Date())
    }

    @MainActor
    private static func open(_ urlString: String) {
        if let url = URL(string: urlString) { NSWorkspace.shared.open(url) }
    }
}
