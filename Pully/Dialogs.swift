import AppKit
import UserNotifications

@MainActor
enum Dialogs {
    /// Asks for a commit message. Returns nil if the user cancels.
    static func askForCommitMessage(changes: [String]) -> String? {
        NSApp.activate(ignoringOtherApps: true)

        let alert = NSAlert()
        alert.messageText = "Push to GitHub"
        let shown = changes.prefix(12).map { $0.trimmingCharacters(in: .whitespaces) }
        var list = shown.joined(separator: "\n")
        if changes.count > shown.count { list += "\n…and \(changes.count - shown.count) more" }
        alert.informativeText = "\(changes.count) changed file\(changes.count == 1 ? "" : "s"):\n\(list)\n\nCommit message:"
        alert.addButton(withTitle: "Push")
        alert.addButton(withTitle: "Cancel")

        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 360, height: 24))
        field.placeholderString = defaultMessage
        alert.accessoryView = field
        alert.window.initialFirstResponder = field

        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let message = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return message.isEmpty ? defaultMessage : message
    }

    private static var defaultMessage: String {
        let date = DateFormatter.localizedString(from: Date(), dateStyle: .medium, timeStyle: .short)
        return "Edits from \(Operations.computerName), \(date)"
    }

    static func showError(_ error: Error) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Pully couldn't finish"
        var text = error.localizedDescription
        if text.count > 2000 { text = String(text.prefix(2000)) + "…" }
        alert.informativeText = text
        alert.runModal()
    }
}

enum Notifier {
    static func requestAuthorization() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { _, _ in }
    }

    static func post(_ body: String) {
        let content = UNMutableNotificationContent()
        content.title = "Pully"
        content.body = body
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}
