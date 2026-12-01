import AppKit
import UniformTypeIdentifiers

/// Saves `AppModel.diagnosticsReport()` as a text file for a bug report.
enum DiagnosticsExporter {
    static func export(from model: AppModel) async {
        let report = await model.diagnosticsReport()
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "MacFan Diagnostics \(Date().formatted(.iso8601.year().month().day())).txt"
        panel.allowedContentTypes = [.plainText]
        panel.message = String(localized: "Attach this file to your GitHub issue. It has no serial number, user name or list of apps.")
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try report.write(to: url, atomically: true, encoding: .utf8)
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            NSAlert(error: error).runModal()
        }
    }
}
