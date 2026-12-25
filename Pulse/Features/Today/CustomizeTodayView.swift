import PulseCore
import SwiftUI

/// Order and visibility of the Today sections, and which metrics are pinned.
struct CustomizeTodayView: View {
    @Environment(Preferences.self) private var preferences
    @Environment(\.dismiss) private var dismiss

    /// Metrics that make sense as a daily value next to the scores.
    static let pinnable: [MetricID] = [
        .hrvRMSSD, .hrvSDNN, .hrvMorning, .restingHeartRate, .energy, .stress, .steps, .activeEnergy, .sleepDuration, .sleepDebt,
        .respiratoryRate, .oxygenSaturation, .wristTemperature, .vo2Max, .bodyMass, .workoutMinutes,
    ]

    var body: some View {
        @Bindable var preferences = preferences
        NavigationStack {
            List {
                Group {
                Section {
                    Toggle("Compact scores", isOn: $preferences.isTodayCompact)
                } footer: { Text("Shows recovery as a line instead of the large gauge.") }

                Section {
                    ForEach(preferences.todaySections) { section in
                        Toggle(isOn: visible(section)) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(section.title)
                                if section == .tonight { Text("Appears in the evening").font(.footnote).foregroundStyle(Palette.textSecondary) }
                            }
                        }
                        .accessibilityIdentifier("customize.\(section.rawValue)")
                    }
                    .onMove { preferences.todaySections.move(fromOffsets: $0, toOffset: $1) }
                } header: { Text("Sections") } footer: { Text("Hold and drag to change the order.") }

                Section {
                    ForEach(preferences.pinnedMetrics) { metric in
                        Text(metric.title)
                    }
                    .onMove { preferences.pinnedMetrics.move(fromOffsets: $0, toOffset: $1) }
                    .onDelete { preferences.pinnedMetrics.remove(atOffsets: $0) }
                    if !available.isEmpty {
                        Menu("Add a metric") {
                            ForEach(available) { metric in Button(metric.title) { withAnimation { preferences.pinnedMetrics.append(metric) } } }
                        }
                    }
                } header: { Text("Your metrics") } footer: { Text("Swipe left to remove. A metric shows up once something has recorded it.") }

                Section {
                    Button("Restore the original layout") {
                        withAnimation {
                            preferences.todaySections = TodaySection.allCases
                            preferences.hiddenTodaySections = []
                            preferences.pinnedMetrics = Preferences.defaultPinned
                            preferences.isTodayCompact = false
                        }
                    }
                }
                }
                .listRowBackground(Palette.surface)
            }
            .scrollContentBackground(.hidden).screenBackground()
            .navigationTitle("Arrange Today").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    private var available: [MetricID] { Self.pinnable.filter { !preferences.pinnedMetrics.contains($0) } }

    private func visible(_ section: TodaySection) -> Binding<Bool> {
        Binding { !preferences.hiddenTodaySections.contains(section) } set: { isOn in
            if isOn { preferences.hiddenTodaySections.remove(section) } else { preferences.hiddenTodaySections.insert(section) }
        }
    }
}
