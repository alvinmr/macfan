import AppKit

/// Decides whether MacFan is in the Dock, and brings the main window forward.
///
/// With "Show in Dock" off, MacFan is an accessory app only while none of its windows is
/// open. An accessory app never owns the menu bar (the previous app's menus stay up while
/// MacFan's window is in front), isn't in Command-Tab, can't minimize to the Dock and has
/// nothing to click after Command-H. So while a window is open, MacFan is a regular app,
/// and it goes back to being menu-bar-only when the last one closes.
final class WindowPresenter {
    private let showsDockIcon: () -> Bool
    /// Opens the SwiftUI main window. Set by a view, the only place `openWindow` exists.
    var openMainWindowAction: (() -> Void)?
    private var observers: [NSObjectProtocol] = []

    init(showsDockIcon: @escaping () -> Bool) {
        self.showsDockIcon = showsDockIcon
    }

    /// Starts following windows as they open and close. Call once, after launch.
    func start() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        let opened = [NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification,
                      NSWindow.didDeminiaturizeNotification]
        for name in opened {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.update() }
            })
        }
        observers.append(center.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { [weak self] note in
            let closing = note.object as? NSWindow
            MainActor.assumeIsolated { self?.update(closing: closing) }
        })
        update()
    }

    /// Applies the Dock setting to the windows open right now.
    /// - Parameter closing: a window about to close, which no longer counts.
    func update(closing: NSWindow? = nil) {
        let hasWindow = NSApp.windows.contains { $0 !== closing && Self.isAppWindow($0) }
        let wanted: NSApplication.ActivationPolicy = showsDockIcon() || hasWindow ? .regular : .accessory
        guard NSApp.activationPolicy() != wanted else { return }
        NSApp.setActivationPolicy(wanted)
        // Becoming regular doesn't hand over the menu bar by itself.
        if wanted == .regular, hasWindow { NSApp.activate() }
    }

    /// Shows the main window in front of everything, whatever state MacFan was left in:
    /// hidden with Command-H, minimized, behind other apps, or closed.
    func openMainWindow() {
        NSApp.unhide(nil)
        if let window = mainWindow, window.isMiniaturized { window.deminiaturize(nil) }
        openMainWindowAction?()
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        // A window SwiftUI just created appears on the next turn of the run loop.
        DispatchQueue.main.async { [weak self] in
            self?.mainWindow?.makeKeyAndOrderFront(nil)
            self?.update()
        }
    }

    private var mainWindow: NSWindow? {
        NSApp.windows.first { $0.identifier?.rawValue.hasPrefix(WindowID.main) == true }
    }

    /// The main window, Settings, update dialogs: titled, standalone windows. Not the menu bar
    /// panel or status item, and not sheets or alerts, which belong to a window already counted.
    static func isAppWindow(_ window: NSWindow) -> Bool {
        guard !(window is NSPanel), window.styleMask.contains(.titled), window.sheetParent == nil else { return false }
        let className = String(describing: type(of: window))
        guard !className.contains("MenuBarExtra"), !className.contains("StatusBar") else { return false }
        return window.isVisible || window.isMiniaturized
    }
}
