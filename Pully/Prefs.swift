import Foundation

/// UserDefaults keys and typed accessors for Pully's settings.
/// The views bind to the same keys with @AppStorage.
enum Prefs {
    static let repoKey = "repoFullName"
    static let cloneURLKey = "repoCloneURL"
    static let localPathKey = "localPath"
    static let baseBranchKey = "baseBranch"
    static let autoMergeKey = "autoMerge"
    static let openPRKey = "openPRInBrowser"

    /// Branches Pully creates for pull requests start with this.
    static let branchPrefix = "pully/"

    private static var defaults: UserDefaults { .standard }

    /// "owner/name"
    static var repo: String { defaults.string(forKey: repoKey) ?? "" }

    static var localPath: String { defaults.string(forKey: localPathKey) ?? "" }

    static var baseBranch: String {
        let value = (defaults.string(forKey: baseBranchKey) ?? "").trimmingCharacters(in: .whitespaces)
        return value.isEmpty ? "main" : value
    }

    static var autoMerge: Bool { defaults.object(forKey: autoMergeKey) as? Bool ?? false }

    static var openPRInBrowser: Bool { defaults.object(forKey: openPRKey) as? Bool ?? true }

    static var isConfigured: Bool { !repo.isEmpty && !localPath.isEmpty }
}
