import PulseCore
import SwiftUI
import WatchKit

/// What this person did last comes first, then the popular ones, then everything by group.
struct WatchStartView: View {
    @Environment(WatchWorkout.self) private var workout
    @AppStorage("recent") private var recent = ""

    private static let popular: [ActivityType] = [.outdoorRun, .walk, .cycling, .strength, .hiit, .yoga]
    private var shown: [ActivityType] {
        let own = recent.split(separator: ",").compactMap { ActivityType(rawValue: String($0)) }.filter(\.runsOnWatch)
        return Array((own + Self.popular.filter { !own.contains($0) }).prefix(6))
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(shown) { row($0) }
                NavigationLink("All activities") {
                    List {
                        ForEach(ActivityGroup.allCases, id: \.self) { group in
                            Section(group.title) { ForEach(ActivityType.allCases.filter { $0.runsOnWatch && $0.profile.group == group }) { row($0) } }
                        }
                    }
                    .navigationTitle("Activities")
                }
                .accessibilityIdentifier("watch.all")
            }
            .navigationTitle("Pulse")
        }
    }

    private func row(_ activity: ActivityType) -> some View {
        Button {
            recent = ([activity.rawValue] + recent.split(separator: ",").map(String.init).filter { $0 != activity.rawValue }).prefix(4).joined(separator: ",")
            Task { await workout.start(activity) }
        } label: {
            Label { Text(activity.title) } icon: { Image(systemName: activity.symbolName).foregroundStyle(Palette.strain) }
        }
        .accessibilityIdentifier("watch.start.\(activity.rawValue)")
    }
}

struct WatchLiveView: View {
    private enum Page { case controls, values }
    @State private var page = Page.values

    var body: some View {
        TabView(selection: $page) {
            WatchControls { page = .values }.tag(Page.controls)
            WatchValues().tag(Page.values)
        }
    }
}

private struct WatchValues: View {
    @Environment(WatchWorkout.self) private var workout
    @Environment(\.isLuminanceReduced) private var isDimmed

    var body: some View {
        // With the wrist down the screen updates once a second at most, so hundredths would only stand still.
        TimelineView(.periodic(from: .now, by: isDimmed ? 10 : 1)) { context in
            let elapsed = workout.elapsed(at: context.date)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    Text(workout.activity.title).font(.footnote).foregroundStyle(Palette.textSecondary)
                    Text(WatchFormat.time(elapsed)).font(.system(.largeTitle, design: .rounded).monospacedDigit())
                        .foregroundStyle(workout.isPaused ? Palette.textSecondary : Palette.energy)
                        .accessibilityIdentifier("watch.time")
                    value(rate(at: context.date), "bpm", color: Palette.heart).accessibilityLabel("Heart rate").accessibilityIdentifier("watch.heartRate")
                    if workout.activity.healthDistance != nil {
                        let distance = WatchFormat.distance(workout.distance ?? 0)
                        value(workout.distance == nil ? "–" : distance.value, distance.unit)
                        if let speed = WatchFormat.rate(workout.distance, elapsed, workout.activity) { value(speed.value, speed.unit) }
                    }
                    value(workout.energy.map { $0.formatted(.number.precision(.fractionLength(0))) } ?? "–", "kcal")
                    if workout.isPaused { Text("Paused").font(.footnote).foregroundStyle(Palette.textSecondary) }
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 6)
            }
        }
    }

    /// An old reading is not the current heart rate.
    private func rate(at date: Date) -> String {
        guard let reading = workout.heartRate, date.timeIntervalSince(reading.date) < 30 else { return "–" }
        return reading.bpm.formatted(.number.precision(.fractionLength(0)))
    }

    private func value(_ text: String, _ unit: String, color: Color = Palette.textPrimary) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(text).font(.system(.title2, design: .rounded).monospacedDigit().weight(.medium)).foregroundStyle(color)
            Text(unit).font(.footnote).foregroundStyle(Palette.textSecondary)
        }
        .accessibilityElement(children: .ignore).accessibilityValue("\(text) \(unit)")
    }
}

private struct WatchControls: View {
    let done: () -> Void
    @Environment(WatchWorkout.self) private var workout
    @State private var confirmsDiscard = false

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                Button(workout.isPaused ? "Continue" : "Pause", systemImage: workout.isPaused ? "play.fill" : "pause.fill") {
                    workout.togglePause()
                    WKInterfaceDevice.current().play(workout.isPaused ? .start : .stop)
                    done()
                }
                .accessibilityIdentifier("watch.pause")
                Button("End and save", systemImage: "checkmark") { workout.end() }.tint(Palette.recovery).accessibilityIdentifier("watch.end")
                // The iPhone keeps the record, so only the iPhone can throw it away.
                if !workout.isJoined { Button("Discard", systemImage: "trash", role: .destructive) { confirmsDiscard = true }.tint(Palette.heart) }
            }
        }
        // From then on the iPhone keeps the record, so it cannot be thrown away here.
        .onChange(of: workout.isJoined) { if workout.isJoined { confirmsDiscard = false } }
        .confirmationDialog("Discard this workout?", isPresented: $confirmsDiscard) {
            Button("Discard", role: .destructive) { workout.discard() }
        } message: { Text("Nothing is saved.") }
    }
}

struct WatchSummaryView: View {
    let summary: WatchWorkout.Summary
    @Environment(WatchWorkout.self) private var workout

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                Text(summary.activity.title).font(.headline)
                line("Time", WatchFormat.time(summary.duration))
                if let rate = summary.averageHeartRate { line("Average", "\(Int(rate.rounded())) bpm") }
                if let distance = summary.distance, distance > 0 {
                    let text = WatchFormat.distance(distance)
                    line("Distance", "\(text.value) \(text.unit)")
                }
                if let energy = summary.energy { line("Energy", "\(Int(energy.rounded())) kcal") }
                Text(note).font(.footnote).foregroundStyle(summary.isSaved ? Palette.textSecondary : Palette.caution).padding(.top, 4)
                Button("Done") { workout.close() }.padding(.top, 4).accessibilityIdentifier("watch.done")
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 6)
        }
    }

    private var note: String {
        let health = summary.isSaved ? "Saved to Apple Health." : "The workout could not be saved to Apple Health."
        return switch summary.phone {
        case .none: summary.isSaved ? health + " Pulse on your iPhone reads it from there." : health
        case .reached: health + " Pulse on your iPhone has it too."
        case .waiting: health + " Your iPhone is out of reach. The workout in Pulse ends there when it is back."
        }
    }

    private func line(_ name: String, _ value: String) -> some View {
        HStack {
            Text(name).foregroundStyle(Palette.textSecondary)
            Spacer()
            Text(value).monospacedDigit()
        }
        .font(.body).accessibilityElement(children: .combine)
    }
}

/// Units follow the region of the watch.
enum WatchFormat {
    private static var isMetric: Bool { Locale.current.measurementSystem == .metric }

    static func time(_ seconds: TimeInterval) -> String {
        Duration.seconds(max(0, seconds.rounded(.down))).formatted(.time(pattern: seconds >= 3_600 ? .hourMinuteSecond : .minuteSecond))
    }

    static func distance(_ meters: Double) -> (value: String, unit: String) {
        ((meters / (isMetric ? 1_000 : 1_609.344)).formatted(.number.precision(.fractionLength(2))), isMetric ? "km" : "mi")
    }

    /// The average so far, in the way the sport counts it.
    static func rate(_ meters: Double?, _ seconds: TimeInterval, _ activity: ActivityType) -> (value: String, unit: String)? {
        guard let meters, meters > 50, seconds > 0, !activity.profile.isDownhill else { return nil }
        let unit = isMetric ? 1_000 : 1_609.344
        switch activity.profile.rate {
        case .pace: return (time(seconds / meters * unit), isMetric ? "/km" : "/mi")
        case .speed: return ((meters / seconds * 3_600 / unit).formatted(.number.precision(.fractionLength(1))), isMetric ? "km/h" : "mph")
        default: return nil
        }
    }
}
