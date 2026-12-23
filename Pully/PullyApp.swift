import SwiftUI
import UserNotifications

@main
struct PullyApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var state = AppState.shared

    var body: some Scene {
        MenuBarExtra {
            MenuContent()
                .environmentObject(state)
        } label: {
            Image(systemName: state.isBusy ? "arrow.triangle.2.circlepath" : "arrow.up.arrow.down")
        }
        .menuBarExtraStyle(.menu)
    }
}

/// The items shown when the menu bar icon is clicked.
struct MenuContent: View {
    @EnvironmentObject private var state: AppState
    @AppStorage(Prefs.repoKey) private var repo = ""
    @AppStorage(Prefs.localPathKey) private var localPath = ""

    private var isConfigured: Bool { !repo.isEmpty && !localPath.isEmpty }

    var body: some View {
        Text(repo.isEmpty ? "No repository chosen" : repo)
        if let status = state.status {
            Text(status)
        }

        Divider()

        Button { state.checkStatus() } label: { Label("Status…", systemImage: "list.bullet.rectangle") }
            .labelStyle(.titleAndIcon)
            .keyboardShortcut("s")
            .disabled(state.isBusy || !isConfigured)
        Button { state.pull() } label: { Label("Pull", systemImage: "arrow.down.circle") }
            .labelStyle(.titleAndIcon)
            .keyboardShortcut("l")
            .disabled(state.isBusy || !isConfigured)
        Button { state.push() } label: { Label("Push…", systemImage: "arrow.up.circle") }
            .labelStyle(.titleAndIcon)
            .keyboardShortcut("p")
            .disabled(state.isBusy || !isConfigured)

        Divider()

        Button("Settings…") { SettingsWindowController.shared.show() }
            .keyboardShortcut(",")

        Divider()

        Button("Quit Pully") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = self
        Notifier.requestAuthorization()

        if !Prefs.isConfigured {
            Task { @MainActor in SettingsWindowController.shared.show() }
        }
    }

    // Show banners even though Pully is technically the active app.
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner])
    }
}
