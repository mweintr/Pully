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

    private func perform(_ label: String, _ work: @escaping () async throws -> String?) {
        guard !isBusy else { return }
        isBusy = true
        status = label
        Task {
            do {
                if let summary = try await work() {
                    status = summary
                    Notifier.post(summary)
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
