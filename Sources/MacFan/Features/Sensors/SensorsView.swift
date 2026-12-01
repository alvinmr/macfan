import AppKit
import MacFanCore
import SwiftUI

struct SensorsView: View {
    @Environment(AppModel.self) private var model
    @Environment(Preferences.self) private var preferences
    @State private var searchText = ""

    var body: some View {
        @Bindable var preferences = preferences

        List {
            ForEach(groups, id: \.category) { group in
                Section {
                    ForEach(group.readings) { reading in
                        SensorRow(reading: reading, history: model.history.values(for: reading.id))
                    }
                } header: {
                    Label(group.category.title, systemImage: group.category.symbol)
                }
            }
        }
        .overlay {
            if groups.isEmpty {
                if searchText.isEmpty {
                    ContentUnavailableView("No Sensors", systemImage: "thermometer.medium.slash",
                                           description: Text("MacFan couldn't find any temperature sensors on this Mac."))
                } else {
                    ContentUnavailableView.search(text: searchText)
                }
            }
        }
        .searchable(text: $searchText, placement: .toolbar, prompt: "Filter sensors")
        .toolbar {
            Toggle(isOn: $preferences.showsUnidentifiedSensors) {
                Label("Show Unidentified Sensors", systemImage: "line.3.horizontal.decrease.circle")
            }
            .help("Show sensors MacFan found but doesn't have a name for yet")
        }
        .navigationTitle("Sensors")
        .navigationSubtitle(Text("\(model.visibleReadings.count) sensors"))
    }

    private var groups: [(category: SensorCategory, readings: [SensorReading])] {
        let filtered = model.visibleReadings.filter { reading in
            searchText.isEmpty
                || reading.sensor.name.localizedCaseInsensitiveContains(searchText)
                || reading.sensor.rawKey.localizedCaseInsensitiveContains(searchText)
        }
        return Dictionary(grouping: filtered, by: \.sensor.category)
            .sorted { $0.key < $1.key }
            .map { ($0.key, $0.value) }
    }
}

private struct SensorRow: View {
    @Environment(Preferences.self) private var preferences
    @Environment(\.showDetail) private var showDetail
    let reading: SensorReading
    let history: [Double]

    var body: some View {
        // A button, not a tap gesture, so the row can be reached with Tab and opened with Space.
        Button { showDetail(.sensor(id: reading.id)) } label: { row }
            .buttonStyle(.plain)
            .help("Click for history")
            .contextMenu { menu }
            .accessibilityLabel(Text(reading.sensor.name))
            .accessibilityValue(accessibilityValue)
            .accessibilityHint(Text("Shows its history"))
    }

    private var row: some View {
        HStack(spacing: Theme.Spacing.m) {
            VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                HStack(spacing: Theme.Spacing.xs) {
                    Text(reading.sensor.name)
                    if preferences.isPinned(reading.id) {
                        Image(systemName: "pin.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .help("Pinned to the sidebar")
                    }
                    if isInMenuBar {
                        Image(systemName: "menubar.rectangle")
                            .foregroundStyle(.secondary)
                            .help("Shown in the menu bar")
                    }
                }
                Text(reading.sensor.rawKey)
                    .font(.caption.monospaced())
                    .foregroundStyle(.tertiary)
            }

            Spacer()

            Sparkline(values: history, tint: reading.level.tint)
                .frame(width: 96, height: 22)

            if reading.level >= .hot {
                // Not colour alone: a symbol marks a hot reading too.
                Image(systemName: reading.level.symbol)
                    .foregroundStyle(reading.level.tint)
                    .accessibilityHidden(true)
            }
            TemperatureText(celsius: reading.celsius, font: .body.weight(.medium), fractionDigits: 1)
                .foregroundStyle(reading.level >= .hot ? reading.level.tint : .primary)
                .frame(minWidth: 56, alignment: .trailing)
        }
        .padding(.vertical, Theme.Spacing.xxs)
        .contentShape(Rectangle())
    }

    @ViewBuilder private var menu: some View {
        Button("Show History") { showDetail(.sensor(id: reading.id)) }
        Button(preferences.isPinned(reading.id) ? "Unpin from Sidebar" : "Pin to Sidebar") {
            preferences.togglePin(reading.id)
        }
        Divider()
        Button(isInMenuBar ? "Show Hottest CPU in Menu Bar" : "Show in Menu Bar") {
            preferences.menuBarSensorID = isInMenuBar ? nil : reading.id
        }
        Button("Use for Smart Curve") {
            preferences.cooling.source = .sensor(id: reading.id)
        }
        Divider()
        Button("Copy Key") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(reading.sensor.rawKey, forType: .string)
        }
    }

    /// What the row shows, including the pin and menu bar marks that are only icons on screen.
    private var accessibilityValue: Text {
        var value = Text("\(preferences.unit.format(reading.celsius, fractionDigits: 1)), ") + Text(reading.level.label)
        if preferences.isPinned(reading.id) { value = value + Text(", ") + Text("pinned to the sidebar") }
        if isInMenuBar { value = value + Text(", ") + Text("shown in the menu bar") }
        return value
    }

    private var isInMenuBar: Bool { preferences.menuBarSensorID == reading.id }
}
