import MacFanCore
import SwiftUI

/// What MacFan has noticed over days and weeks: whether this Mac cools as well as it used
/// to, and when it ran hot. Hidden until there's something worth saying; while Cooling
/// Health is still learning, it learns silently.
struct NoticedCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let comparison = model.coolingComparison
        let ongoing = model.hotMomentInProgress
        let week = model.insights.moments.filter { $0.end >= Date().addingTimeInterval(-7 * 24 * 3600) }

        if comparison != nil || ongoing != nil || !week.isEmpty {
            Card {
                VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                    if let comparison {
                        CoolingHealthRow(comparison: comparison)
                    }
                    if comparison != nil, ongoing != nil || !week.isEmpty {
                        Divider()
                    }
                    if let ongoing {
                        HotMomentRow(moment: ongoing, isOngoing: true)
                    } else if let latest = week.first {
                        HotMomentsSummary(latest: latest, count: week.count)
                    }
                }
            }
        }
    }
}

// MARK: - Cooling health

private struct CoolingHealthRow: View {
    @Environment(Preferences.self) private var preferences
    let comparison: CoolingComparison

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                Text(title).font(.headline)
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } icon: {
            Image(systemName: symbol).foregroundStyle(tint)
        }
        .accessibilityElement(children: .combine)
    }

    private var change: String {
        let delta = preferences.unit.convertDelta(fromCelsius: abs(comparison.riseChange))
        return delta.formatted(.number.precision(.fractionLength(0))) + "°"
    }

    private var title: String {
        switch comparison.verdict {
        case .usual:
            String(localized: "Cooling as well as usual")
        case .warmer:
            String(localized: "Running \(change) warmer than usual")
        case .fansWorkingHarder:
            String(localized: "Fans working \(Int(((comparison.rpmChange ?? 0) * 100).rounded()))% harder than usual")
        }
    }

    private var detail: String {
        switch comparison.verdict {
        case .usual:
            String(localized: "This week your Mac stayed as cool as in the weeks before, doing the same kind of work.")
        case .warmer:
            String(localized: "Compared with the weeks before, doing the same kind of work. Dust in the vents or a warmer room are the usual causes. Keep the vents clear, or have them cleaned if it stays this way.")
        case .fansWorkingHarder:
            String(localized: "To stay as cool as in the weeks before, doing the same kind of work. This is often the first sign of dust in the vents.")
        }
    }

    private var symbol: String {
        comparison.verdict == .usual ? "checkmark.seal" : "wind"
    }

    private var tint: Color {
        comparison.verdict == .usual ? .green : .orange
    }
}

// MARK: - Hot moments

/// "Ran hot twice this week · last yesterday at 14:20 · Xcode 61%", with the full list a click away.
private struct HotMomentsSummary: View {
    @Environment(AppModel.self) private var model
    let latest: HotMoment
    let count: Int
    @State private var showsAll = false

    var body: some View {
        HStack(alignment: .top) {
            Label {
                VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                    Text(count == 1 ? "Ran hot once this week" : "Ran hot \(count) times this week")
                        .font(.headline)
                    HStack(spacing: Theme.Spacing.xs) {
                        Text("Last \(latest.start, format: .relative(presentation: .named, unitsStyle: .wide))")
                        if let culprit = latest.culprits.first {
                            Text("·")
                            AppIcon(culprit: culprit, size: 14)
                            Text("\(culprit.name) \(CPUPercent.format(culprit.share))")
                        }
                    }
                    .font(.callout)
                    .foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: "flame").foregroundStyle(TemperatureLevel.hot.tint)
            }
            .accessibilityElement(children: .combine)

            Spacer()

            Button("Show All") { showsAll = true }
                .buttonStyle(.link)
                .font(.callout)
                .popover(isPresented: $showsAll, arrowEdge: .bottom) {
                    HotMomentsList()
                        .environment(model)
                        .environment(model.preferences)
                }
        }
    }
}

/// Every remembered hot moment (the last 30 days), newest first.
private struct HotMomentsList: View {
    @Environment(AppModel.self) private var model
    @State private var confirmsClear = false

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            Text("Times your Mac ran hot or slowed itself down for at least 30 seconds, and the apps that were busy.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                    ForEach(model.insights.moments) { moment in
                        HotMomentRow(moment: moment, isOngoing: false)
                        Divider()
                    }
                }
            }
            .frame(maxHeight: 360)

            Button("Clear History…", role: .destructive) { confirmsClear = true }
                .confirmationDialog("Clear all hot moments?", isPresented: $confirmsClear) {
                    Button("Clear History", role: .destructive) { model.clearHotMoments() }
                } message: {
                    Text("Cooling Health keeps what it has learned.")
                }
        }
        .padding(Theme.Spacing.l)
        .frame(width: 460)
    }
}

private struct HotMomentRow: View {
    @Environment(Preferences.self) private var preferences
    let moment: HotMoment
    let isOngoing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            HStack(alignment: .firstTextBaseline) {
                if isOngoing {
                    Text("Running hot now")
                        .font(.headline)
                        .foregroundStyle(TemperatureLevel.hot.tint)
                } else {
                    Text(moment.start, format: .relative(presentation: .named, unitsStyle: .wide))
                        .font(.headline)
                    Text(moment.start, format: .dateTime.hour().minute())
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: Theme.Spacing.m)
                Text(summary)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
            }

            // One app per line, so long names don't wrap into each other.
            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                ForEach(culprits, id: \.id) { culprit in
                    HStack(spacing: Theme.Spacing.s) {
                        AppIcon(culprit: culprit, size: 16)
                        Text(culprit.name)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: Theme.Spacing.m)
                        Text(CPUPercent.format(culprit.share))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    .font(.callout)
                }
            }
        }
        .padding(.vertical, Theme.Spacing.xxs)
        .accessibilityElement(children: .combine)
    }

    /// Moments recorded before MacFan 0.6 kept copies of one tool apart ("ffmpeg 13%",
    /// "ffmpeg 3%"); show them as one, as newer moments are.
    private var culprits: [HotMoment.Culprit] {
        var merged: [HotMoment.Culprit] = []
        for culprit in moment.culprits {
            if culprit.bundlePath == nil, let index = merged.firstIndex(where: { $0.bundlePath == nil && $0.name == culprit.name }) {
                let first = merged[index]
                merged[index] = .init(id: first.id, name: first.name, bundlePath: nil, share: first.share + culprit.share)
            } else {
                merged.append(culprit)
            }
        }
        return merged.sorted { $0.share > $1.share }
    }

    /// "97° CPU 3 · 4 min · slowed down 2 min"
    private var summary: String {
        var parts = ["\(preferences.unit.format(moment.peakCelsius)) \(moment.peakSensor)", minutes(moment.duration)]
        if moment.throttledSeconds >= 30 {
            parts.append(String(localized: "slowed down \(minutes(moment.throttledSeconds))"))
        }
        return parts.joined(separator: " · ")
    }

    private func minutes(_ seconds: TimeInterval) -> String {
        Duration.seconds(max(seconds, 60)).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
    }
}
