import SwiftUI

/// Tracks whether an operation is running and what happened last.
@MainActor
final class AppState: ObservableObject {
    static let shared = AppState()

    @Published private(set) var isBusy = false
    @Published private(set) var status: String?

    func pull() {
        perform("Pulling…") { try await Operations.pull() }
    }

    func push() {
        perform("Pushing…") { try await Operations.push() }
    }

    func checkStatus() {
        // The result appears in its own dialog, so a notification would only repeat it.
        perform("Checking status…", notify: false) { try await Operations.status() }
    }

    private func perform(_ label: String, notify: Bool = true, _ work: @escaping () async throws -> String?) {
        guard !isBusy else { return }
        isBusy = true
        status = label
        Task {
            do {
                if let summary = try await work() {
                    status = summary
                    if notify { Notifier.post(summary) }
                } else {
                    status = nil   // cancelled
                }
            } catch {
                status = "Last attempt failed."
                Dialogs.showError(error)
            }
            isBusy = false
        }
    }
}
