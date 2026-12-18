import AppKit
import ServiceManagement
import SwiftUI

/// Hosts the settings view in a plain AppKit window, which behaves reliably in a menu bar app.
@MainActor
final class SettingsWindowController {
    static let shared = SettingsWindowController()
    private var window: NSWindow?

    func show() {
        if window == nil {
            let hosting = NSHostingController(rootView: SettingsView())
            hosting.sizingOptions = .preferredContentSize
            let window = NSWindow(contentViewController: hosting)
            window.title = "Pully Settings"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.center()
            self.window = window
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

@MainActor
final class SettingsModel: ObservableObject {
    @Published var repos: [GitHubRepo] = []
    @Published var isLoading = false
    @Published var repoMessage: String?
    @Published var tokenSource: GitHub.TokenSource = .none
    @Published var folderWarning: String?
    @Published var isCloning = false
    @Published var cloneError: String?

    func loadRepositories() {
        guard !isLoading else { return }
        isLoading = true
        repoMessage = nil
        Task {
            tokenSource = await GitHub.tokenSource()
            if tokenSource == .none {
                repoMessage = "Add a token above, or sign in with the GitHub CLI (gh auth login), to list your repositories."
            } else {
                do {
                    repos = try await GitHub.listRepositories()
                    repoMessage = "\(repos.count) repositories."
                } catch {
                    repoMessage = error.localizedDescription
                }
            }
            isLoading = false
        }
    }

    /// Warns when the chosen folder isn't a clone of the chosen repository.
    func checkFolder(path: String, repo: String) {
        guard !path.isEmpty else { folderWarning = nil; return }
        Task {
            let git = Git(directory: URL(fileURLWithPath: (path as NSString).expandingTildeInPath))
            guard let remote = try? await git.remoteURL() else {
                folderWarning = "This folder isn't a git repository with an “origin” remote."
                return
            }
            let normalized = remote.lowercased().replacingOccurrences(of: ".git", with: "")
            if !repo.isEmpty && !normalized.hasSuffix(repo.lowercased()) {
                folderWarning = "This folder is a clone of \(remote), not \(repo)."
            } else {
                folderWarning = nil
            }
        }
    }

    /// Clones `repo` into a new folder inside `parent` and returns its path.
    func clone(repo: String, url: String, into parent: URL) async -> String? {
        let name = repo.split(separator: "/").last.map(String.init) ?? repo
        let destination = parent.appendingPathComponent(name)
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            cloneError = "\(destination.path) already exists. Choose it with “Choose…” instead."
            return nil
        }
        isCloning = true
        cloneError = nil
        defer { isCloning = false }
        do {
            let source = url.isEmpty ? "https://github.com/\(repo).git" : url
            try await Git(directory: parent).network(["clone", source, destination.path])
            return destination.path
        } catch {
            cloneError = error.localizedDescription
            return nil
        }
    }
}

struct SettingsView: View {
    @StateObject private var model = SettingsModel()

    @AppStorage(Prefs.repoKey) private var repo = ""
    @AppStorage(Prefs.cloneURLKey) private var cloneURL = ""
    @AppStorage(Prefs.localPathKey) private var localPath = ""
    @AppStorage(Prefs.baseBranchKey) private var baseBranch = "main"
    @AppStorage(Prefs.autoMergeKey) private var autoMerge = true
    @AppStorage(Prefs.openPRKey) private var openPR = true

    @State private var token = Keychain.read() ?? ""
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?

    var body: some View {
        Form {
            Section("GitHub") {
                SecureField("Personal access token", text: $token)
                HStack {
                    Text(tokenHelp)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Save") {
                        Keychain.save(token)
                        model.loadRepositories()
                    }
                }
            }

            Section("Repository") {
                HStack {
                    Picker("Repository", selection: $repo) {
                        if repo.isEmpty {
                            Text("Choose…").tag("")
                        } else if !model.repos.contains(where: { $0.fullName == repo }) {
                            Text(repo).tag(repo)
                        }
                        ForEach(model.repos) { item in
                            Text(item.fullName).tag(item.fullName)
                        }
                    }
                    Button {
                        model.loadRepositories()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .help("Reload the list of repositories")
                    .disabled(model.isLoading)
                }
                if model.isLoading {
                    ProgressView().controlSize(.small)
                } else if let message = model.repoMessage {
                    Text(message).font(.caption).foregroundStyle(.secondary)
                }

                LabeledContent("Local clone") {
                    HStack {
                        Text(localPath.isEmpty ? "Not set" : (localPath as NSString).abbreviatingWithTildeInPath)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(localPath.isEmpty ? Color.secondary : Color.primary)
                        Button("Choose…", action: chooseFolder)
                        Button("Clone…", action: cloneRepository)
                            .disabled(repo.isEmpty || model.isCloning)
                    }
                }
                if model.isCloning {
                    HStack { ProgressView().controlSize(.small); Text("Cloning…").font(.caption) }
                }
                if let warning = model.cloneError ?? model.folderWarning {
                    Text(warning).font(.caption).foregroundStyle(.orange)
                }

                TextField("Base branch", text: $baseBranch)
            }

            Section("Push") {
                Toggle("Open the pull request in my browser", isOn: $openPR)
                    .disabled(autoMerge)
                Toggle("Merge the pull request right away", isOn: $autoMerge)
                Text("Push sends your changes to a new branch on GitHub and opens a pull request into the base branch. Your folder stays on the base branch. With “Merge right away,” Pully squash-merges the pull request at once and brings your folder up to date.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section("General") {
                Toggle("Launch Pully at login", isOn: $launchAtLogin)
                if let loginError {
                    Text(loginError).font(.caption).foregroundStyle(.orange)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 540, height: 620)
        .onAppear {
            model.loadRepositories()
            model.checkFolder(path: localPath, repo: repo)
        }
        .onChange(of: repo) { newValue in
            if let chosen = model.repos.first(where: { $0.fullName == newValue }) {
                cloneURL = chosen.cloneUrl
                baseBranch = chosen.defaultBranch
            }
            model.checkFolder(path: localPath, repo: newValue)
        }
        .onChange(of: localPath) { newValue in
            model.checkFolder(path: newValue, repo: repo)
        }
        .onChange(of: launchAtLogin) { enabled in
            setLaunchAtLogin(enabled)
        }
    }

    private var tokenHelp: String {
        switch model.tokenSource {
        case .keychain:
            return "Using the token saved in your keychain."
        case .githubCLI:
            return "Using your GitHub CLI login. A token here is optional."
        case .none:
            return "Needs the “repo” scope. Or leave blank and sign in with the GitHub CLI."
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = "Choose the folder of your local clone of \(repo.isEmpty ? "the repository" : repo)."
        panel.prompt = "Choose"
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            localPath = url.path
        }
    }

    private func cloneRepository() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = "Choose where to put the clone of \(repo). Pully creates a folder for it there."
        panel.prompt = "Clone Here"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let parent = panel.url else { return }
        Task {
            if let path = await model.clone(repo: repo, url: cloneURL, into: parent) {
                localPath = path
            }
        }
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            loginError = nil
        } catch {
            loginError = error.localizedDescription
        }
        let actual = SMAppService.mainApp.status == .enabled
        if actual != launchAtLogin { launchAtLogin = actual }
    }
}
