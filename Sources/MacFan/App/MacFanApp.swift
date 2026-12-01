import AppKit
import SwiftUI
import UserNotifications

@main
struct MacFanApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    private let model = AppModel.shared

    var body: some Scene {
        Window("MacFan", id: WindowID.main) {
            RootView()
                .environment(model)
                .environment(model.preferences)
                .frame(minWidth: 760, minHeight: 520)
        }
        .defaultSize(width: 960, height: 660)
        .windowToolbarStyle(.unified)
        .commands {
            NavigationCommands()
            CommandGroup(after: .appInfo) {
                if model.updates.isAvailable {
                    Button("Check for Updates…") { model.updates.checkForUpdates() }
                        .disabled(!model.updates.canCheckForUpdates)
                }
            }
            CommandGroup(replacing: .help) {
                Link("MacFan on GitHub", destination: AppLinks.repository)
                Link("Report an Issue…", destination: AppLinks.newIssue)
                Button("Export Diagnostics…") { Task { await DiagnosticsExporter.export(from: model) } }
                Link("Tested Macs", destination: AppLinks.compatibility)
                Divider()
                Link("Release Notes", destination: AppLinks.releases)
            }
        }

        MenuBarExtra {
            MenuBarPanel()
                .environment(model)
                .environment(model.preferences)
        } label: {
            MenuBarLabel()
                .environment(model)
                .environment(model.preferences)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .environment(model)
                .environment(model.preferences)
        }
    }
}

enum WindowID {
    static let main = "main"
}

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        let model = AppModel.shared
        model.windows.start()
        model.start()
        // Notifications need an app bundle; `swift run` binaries have none.
        if Bundle.main.bundleIdentifier != nil { UNUserNotificationCenter.current().delegate = self }
    }

    /// Opening MacFan again from Finder, Spotlight or the Dock while it runs with no window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        guard !hasVisibleWindows else { return true }
        AppModel.shared.windows.openMainWindow()
        return false
    }

    /// Clicking a "running hot" alert shows MacFan.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        await MainActor.run { AppModel.shared.windows.openMainWindow() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        AppModel.shared.prepareForTermination()
    }

    /// Closing the window keeps MacFan in the menu bar.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}
