import AppKit

/// The Status, Pull, and Push workflows. Each returns a short summary for the menu and a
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

    // MARK: Status

    /// Reports changed files and how the current branch compares with GitHub. Fetches
    /// first so the comparison is current, but never touches the working files.
    static func status() async throws -> String? {
        let ctx = try context()
        let git = ctx.git

        // Being offline shouldn't hide the local half of the answer.
        var fetched = true
        do {
            try await git.network(["fetch", "--prune", "origin"])
        } catch {
            fetched = false
        }

        let current = try await git.currentBranch()
        let changes = try await git.changes()

        var parts = [current == "HEAD" ? "Not on any branch" : "On \(current)"]
        parts.append(changes.isEmpty
            ? "no changed files"
            : "\(changes.count) changed file\(changes.count == 1 ? "" : "s")")
        if !fetched {
            parts.append("couldn't reach GitHub to compare")
        } else if current != "HEAD" {
            parts.append(await comparison(git: git, branch: current))
        }
        let summary = parts.joined(separator: ", ") + "."

        await Dialogs.showStatus(repo: ctx.repo, summary: summary, changes: changes)
        return summary
    }

    /// How HEAD compares with the same branch on GitHub, such as "2 commits behind GitHub".
    private static func comparison(git: Git, branch: String) async -> String {
        // Prints "<commits only on GitHub>\t<commits only here>".
        let range = "refs/remotes/origin/\(branch)...HEAD"
        guard let output = try? await git.run(["rev-list", "--left-right", "--count", range]) else {
            return "not on GitHub yet"
        }
        let counts = output.split(whereSeparator: \.isWhitespace).compactMap { Int($0) }
        guard counts.count == 2 else { return "couldn't compare with GitHub" }
        let (behind, ahead) = (counts[0], counts[1])
        func commits(_ n: Int) -> String { "\(n) commit\(n == 1 ? "" : "s")" }

        switch (behind, ahead) {
        case (0, 0): return "up to date with GitHub"
        case (_, 0): return "\(commits(behind)) behind GitHub"
        case (0, _): return "\(commits(ahead)) ahead of GitHub"
        default: return "\(commits(behind)) behind and \(commits(ahead)) ahead of GitHub"
        }
    }

    // MARK: Pull

    static func pull() async throws -> String? {
        let ctx = try context()
        let git = ctx.git
        let before = try await git.head()

        try await git.network(["fetch", "--prune", "origin"])
        let current = try await git.currentBranch()

        if current.hasPrefix(Prefs.branchPrefix) {
            // Left over from an earlier version of Pully, which switched branches on Push.
            let pr = try await GitHub.pullRequest(repo: ctx.repo, branch: current)
            if let pr, pr.isOpen {
                await open(pr.htmlUrl)
                return "You're on \(current), and pull request #\(pr.number) is still open. Merge or close it on GitHub, then Pull again to return to \(ctx.base)."
            }
            try await returnToBase(git: git, base: ctx.base, leaving: current)
            let status = try await summary(git: git, since: before, branch: ctx.base)
            return "Back on \(ctx.base). " + status
        }

        if current != ctx.base {
            // Some other branch of the user's own: an ordinary pull.
            try await git.network(["pull", "--autostash"])
            return try await summary(git: git, since: before, branch: current)
        }

        try await git.network(["pull", "--ff-only", "--autostash", "origin", ctx.base])
        await forgetFinishedPullRequest(repo: ctx.repo)
        return try await summary(git: git, since: before, branch: ctx.base)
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

    /// Stops tracking the open pull request once it has been merged or closed.
    private static func forgetFinishedPullRequest(repo: String) async {
        guard let branch = Prefs.openPRBranch else { return }
        if let pr = try? await GitHub.pullRequest(repo: repo, branch: branch), !pr.isOpen {
            Prefs.openPRBranch = nil
        }
    }

    // MARK: Push

    /// Pushes every changed file without ever leaving the base branch: the commit is
    /// built straight from the working files and sent to a pully/ branch on GitHub.
    static func push() async throws -> String? {
        let ctx = try context()
        let git = ctx.git

        let current = try await git.currentBranch()
        guard current == ctx.base else {
            throw PullyError.wrongBranch(current: current, base: ctx.base)
        }

        let changes = try await git.changes()
        guard !changes.isEmpty else { return "Nothing to push: no files have changed." }

        guard let message = await Dialogs.askForCommitMessage(changes: changes) else { return nil }
        let title = message.split(separator: "\n").first.map(String.init) ?? message

        try await git.network(["fetch", "--prune", "origin"])

        // With "merge right away" off, keep adding to the pull request that's still open.
        var branch = newBranchName()
        var parent = try await git.head()
        var existing: PullRequest?
        if let tracked = Prefs.openPRBranch {
            if let pr = try await GitHub.pullRequest(repo: ctx.repo, branch: tracked), pr.isOpen,
               let tip = try? await git.run(["rev-parse", "--verify", "refs/remotes/origin/\(tracked)"]) {
                branch = tracked
                parent = tip
                existing = pr
            } else {
                Prefs.openPRBranch = nil
            }
        }

        // Build the commit from the working files without moving HEAD off the base branch.
        try await git.run(["add", "--all"])
        let tree = try await git.run(["write-tree"])
        let parentTree = try await git.run(["rev-parse", "\(parent)^{tree}"])
        guard tree != parentTree else {
            if let existing { return "Nothing new to push: pull request #\(existing.number) already has these changes." }
            return "Nothing to push: no files have changed."
        }
        let commit = try await git.run(["commit-tree", tree, "-p", parent, "-m", message])
        try await git.network(["push", "origin", "\(commit):refs/heads/\(branch)"])

        let pr: PullRequest
        if let existing {
            pr = existing
        } else {
            pr = try await GitHub.createPullRequest(
                repo: ctx.repo, head: branch, base: ctx.base, title: title,
                body: "Pushed with Pully from \(computerName).")
        }

        guard Prefs.autoMerge else {
            Prefs.openPRBranch = branch
            if Prefs.openPRInBrowser { await open(pr.htmlUrl) }
            return existing != nil
                ? "Added your changes to pull request #\(pr.number)."
                : "Opened pull request #\(pr.number) into \(ctx.base)."
        }

        do {
            try await mergeWithRetry(repo: ctx.repo, number: pr.number, title: title)
        } catch {
            Prefs.openPRBranch = branch
            await open(pr.htmlUrl)
            throw PullyError.api("Pull request #\(pr.number) was created but couldn't be merged. \(error.localizedDescription)")
        }
        Prefs.openPRBranch = nil
        try? await GitHub.deleteBranch(repo: ctx.repo, branch: branch)

        // The merged commit holds exactly the edits already in the working files, so
        // fast-forwarding main leaves the folder as it is, and clean.
        try await git.network(["pull", "--ff-only", "--autostash", "origin", ctx.base])
        _ = try? await git.network(["fetch", "--prune", "origin"])
        return "Pushed and merged pull request #\(pr.number) into \(ctx.base)."
    }

    /// GitHub works out whether a new pull request can merge in the background, so
    /// a merge right after creating one can be refused for a moment. Try a few times.
    private static func mergeWithRetry(repo: String, number: Int, title: String) async throws {
        var attempt = 0
        while true {
            do {
                try await GitHub.mergePullRequest(repo: repo, number: number, title: title)
                return
            } catch {
                attempt += 1
                if attempt >= 5 { throw error }
                try await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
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
