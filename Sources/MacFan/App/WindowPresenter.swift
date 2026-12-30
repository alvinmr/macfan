import AppKit

/// The Dock preference applies even while the main window or Settings is open.
final class WindowPresenter {
    private let showsDockIcon: () -> Bool
    /// Opens the SwiftUI main window. Set by a view, the only place `openWindow` exists.
    var openMainWindowAction: (() -> Void)?

    init(showsDockIcon: @escaping () -> Bool) {
        self.showsDockIcon = showsDockIcon
    }

    func start() {
        update()
        // SwiftUI creates its first Window on launch, including in accessory apps.
        if !showsDockIcon() { mainWindow?.close() }
    }

    func update() {
        let wanted: NSApplication.ActivationPolicy = showsDockIcon() ? .regular : .accessory
        guard NSApp.activationPolicy() != wanted else { return }
        guard NSApp.setActivationPolicy(wanted) else { return }
        // Promoting a visible Settings or main window also needs a menu handoff.
        if wanted == .regular, NSApp.windows.contains(where: {
            $0.isVisible && $0.styleMask.contains(.titled) && !($0 is NSPanel)
        }) {
            NSApp.activate()
        }
    }

    /// Shows the main window in front of everything, whatever state MacFan was left in:
    /// hidden with Command-H, minimized, behind other apps, or closed.
    func openMainWindow() {
        NSApp.unhide(nil)
        if let window = mainWindow, window.isMiniaturized { window.deminiaturize(nil) }
        openMainWindowAction?()
        NSApp.activate()
        // A window SwiftUI just created appears on the next turn of the run loop.
        DispatchQueue.main.async { [weak self] in
            self?.mainWindow?.makeKeyAndOrderFront(nil)
        }
    }

    private var mainWindow: NSWindow? {
        NSApp.windows.first { $0.identifier?.rawValue.hasPrefix(WindowID.main) == true }
    }
}
