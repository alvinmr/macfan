import AppKit
import MacFanCore
import SwiftUI

/// The menu bar stays available even before the first sensor sample arrives.
struct MenuBarLabel: View {
    @Environment(AppModel.self) private var model
    @Environment(Preferences.self) private var preferences
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let readout = MenuBarReadout(content: model.menuBarContent, display: preferences.menuBarDisplay,
                                     showsThermometer: preferences.showsMenuBarThermometer)
        Image(nsImage: readout.template)
            .accessibilityLabel(Text(verbatim: readout.description))
            // Settings take effect now rather than on the next refresh.
            .onChange(of: preferences.menuBarDisplay) { model.updateMenuBarContent() }
            .onChange(of: preferences.unit) { model.updateMenuBarContent() }
            .onChange(of: preferences.menuBarSensorID) { model.updateMenuBarContent() }
            // Always on screen, so AppKit code (reopen, notification clicks) can open the window through it.
            .onAppear {
                let openWindow = openWindow
                model.windows.openMainWindowAction = { openWindow(id: WindowID.main) }
            }
    }
}

private struct MenuBarReadout: View {
    let content: MenuBarContent
    let display: MenuBarDisplay
    let showsThermometer: Bool

    // MenuBarExtra extracts a plain title and symbol from SwiftUI labels,
    // discarding font and frame modifiers. Render the whole label as one template.
    var template: NSImage {
        let renderer = ImageRenderer(content: self)
        renderer.scale = 2
        let image = renderer.nsImage ?? NSImage(systemSymbolName: "fan", accessibilityDescription: nil) ?? NSImage()
        image.isTemplate = true
        image.accessibilityDescription = description
        return image
    }

    var description: String {
        let readings: [String?] = switch display {
        case .temperature: [content.temperature]
        case .fanSpeed: [content.rpm.map { "\($0) RPM" } ?? content.temperature]
        case .both: [content.temperature, content.rpm.map { "\($0) RPM" }]
        case .iconOnly: []
        }
        let severity = content.level.map { String(localized: $0.label) }
        return (["MacFan", severity] + readings).compactMap { $0 }.joined(separator: ", ")
    }

    var body: some View {
        HStack(spacing: Theme.Spacing.xs) {
            if display == .fanSpeed {
                Image(systemName: "fan")
            } else if display == .iconOnly || showsThermometer {
                Image(systemName: (content.level ?? .cool).symbol)
                    .frame(width: 18)
            }
            switch display {
            case .temperature:
                temperature
            case .fanSpeed:
                field(content.rpm ?? content.temperature, sample: 88_888.formatted())
            case .both:
                temperature
                Text("·")
                field(content.rpm, sample: 88_888.formatted())
            case .iconOnly:
                EmptyView()
            }
        }
        .font(.system(size: 13, weight: .medium).monospacedDigit())
        .foregroundStyle(.black)
        .frame(height: 18)
        .fixedSize()
    }

    private var temperature: some View {
        let value = content.temperature ?? "—"
        return Text(verbatim: value)
            .underline(content.level == .critical && !showsThermometer)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .frame(width: 32, alignment: .trailing)
    }

    /// Reserve the widest reading in the current font and locale. Keep each
    /// field anchored independently when digit counts or grouping change.
    private func field(_ value: String?, sample: String) -> some View {
        Text(verbatim: sample)
            .hidden()
            .overlay(alignment: .trailing) {
                Text(verbatim: value ?? "—")
                    .fixedSize()
            }
    }
}

/// The quick glance: status, the parts that matter, fans, and the one control people reach for.
struct MenuBarPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.l) {
            header

            VStack(spacing: Theme.Spacing.s) {
                ForEach(model.summaries.filter { $0.category.isSafetyRelevant }) { summary in
                    HStack {
                        Label(summary.category.title, systemImage: summary.category.symbol)
                        Spacer()
                        TemperatureText(celsius: summary.hottest.celsius, font: .body.weight(.medium))
                            .foregroundStyle(summary.level >= .hot ? summary.level.tint : .primary)
                    }
                }
                if let watts = model.snapshot.systemPower {
                    HStack {
                        Label("Power Draw", systemImage: "bolt")
                        Spacer()
                        Text(Watts.format(watts)).font(.body.weight(.medium)).monospacedDigit()
                    }
                }
            }

            Divider()
            activity

            if !model.snapshot.fans.isEmpty {
                Divider()
                fans
            }

            Divider()
            footer
        }
        .padding(Theme.Spacing.l)
        .frame(width: 300)
        .whileVisible { await model.keepDisplayCurrent() }
        .whileVisible { await model.watchActivity() }
    }

    private var header: some View {
        let status = model.status
        return HStack(alignment: .top, spacing: Theme.Spacing.m) {
            Image(systemName: status.level.symbol)
                .font(.title2)
                .foregroundStyle(status.level.tint)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                Text(status.headline).font(.headline)
                Text(status.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    // MenuBarExtra can reopen with its previous window height. Keep the three
    // rows in the layout while watchActivity clears and resamples the list.
    private var activity: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Text("Using the CPU").font(.caption).foregroundStyle(.secondary)
            ForEach(0..<3) { index in
                if model.topApps.indices.contains(index) {
                    AppActivityRow(app: model.topApps[index])
                } else {
                    Color.clear.frame(height: AppActivityRow.iconSize)
                }
            }
        }
        .overlay {
            if model.topApps.isEmpty {
                ProgressView("Measuring…").controlSize(.small)
            }
        }
    }

    private var fans: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            ForEach(model.snapshot.fans) { fan in
                HStack {
                    Text(fan.name)
                    Spacer()
                    RPMText(rpm: fan.currentRPM).foregroundStyle(.secondary)
                }
            }

            Picker("Cooling", selection: Binding(
                get: { model.preferences.cooling.mode },
                set: { model.setCoolingMode($0) }
            )) {
                ForEach(CoolingMode.allCases, id: \.self) { mode in
                    Text(mode.shortTitle).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            if model.preferences.cooling.mode.requiresHelper && !model.helper.isReady {
                Button {
                    openMainWindow()
                } label: {
                    Label("Finish setup to control fans…", systemImage: "lock.shield")
                        .font(.caption)
                }
                .buttonStyle(.link)
            }
        }
    }

    private var footer: some View {
        HStack {
            Button("Open MacFan", action: openMainWindow)
            Spacer()
            SettingsLink {
                Image(systemName: "gearshape")
            }
            .help("Settings")
            .accessibilityLabel("Settings")
            Button {
                NSApp.terminate(nil)
            } label: {
                Image(systemName: "power")
            }
            .help("Quit MacFan. Fans return to macOS.")
            .accessibilityLabel("Quit MacFan")
            .accessibilityHint("Fans return to macOS")
        }
        .buttonStyle(.borderless)
    }

    private func openMainWindow() {
        model.windows.openMainWindowAction = { openWindow(id: WindowID.main) }
        model.windows.openMainWindow()
    }
}
