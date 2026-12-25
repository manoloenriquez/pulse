import ActivityKit
import SwiftUI
import WidgetKit

struct WorkoutLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: WorkoutActivityAttributes.self) { context in
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label(context.attributes.title, systemImage: context.attributes.symbolName)
                        .font(.subheadline.weight(.semibold)).foregroundStyle(Palette.textSecondary)
                    Spacer()
                    if context.state.pausedElapsed != nil { Text("Paused").font(.subheadline.weight(.semibold)).foregroundStyle(Palette.energy) }
                }
                HStack(alignment: .firstTextBaseline) {
                    ActivityTimer(state: context.state).font(.system(size: 40, weight: .semibold).width(.expanded).monospacedDigit())
                    Spacer()
                    HeartRateLabel(state: context.state).font(.title2.weight(.semibold).monospacedDigit())
                }
                HStack {
                    if let detail = context.state.detail { Text(detail) }
                    Spacer()
                    RestLabel(state: context.state)
                }
                .font(.subheadline).foregroundStyle(Palette.textSecondary)
            }
            .foregroundStyle(Palette.textPrimary)
            .padding(16)
            .activityBackgroundTint(Palette.surface)
            .activitySystemActionForegroundColor(Palette.textPrimary)
            .widgetURL(URL(string: "pulse://workout/active"))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    ActivityTimer(state: context.state).font(.system(.title, weight: .semibold).width(.expanded).monospacedDigit()).padding(.leading, 6)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    HeartRateLabel(state: context.state).font(.title2.weight(.semibold).monospacedDigit()).padding(.trailing, 6)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        Text(context.state.detail ?? context.attributes.title)
                        Spacer()
                        RestLabel(state: context.state)
                    }
                    .font(.subheadline).foregroundStyle(.secondary).padding(.horizontal, 6)
                }
            } compactLeading: {
                Image(systemName: context.attributes.symbolName).foregroundStyle(Palette.strain)
            } compactTrailing: {
                ActivityTimer(state: context.state).font(.caption.weight(.semibold).monospacedDigit()).frame(maxWidth: 56)
            } minimal: {
                Image(systemName: context.attributes.symbolName).foregroundStyle(Palette.strain)
            }
            .widgetURL(URL(string: "pulse://workout/active"))
        }
    }
}

/// Counts on its own through the system timer text, so no updates are spent on the clock.
private struct ActivityTimer: View {
    let state: WorkoutActivityAttributes.ContentState
    var body: some View {
        if let paused = state.pausedElapsed {
            let total = Int(paused)
            Text(total >= 3600 ? String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
                 : String(format: "%d:%02d", total / 60, total % 60))
        } else {
            Text(timerInterval: state.timerStart...state.timerStart.addingTimeInterval(12 * 3600), countsDown: false)
        }
    }
}

private struct HeartRateLabel: View {
    let state: WorkoutActivityAttributes.ContentState
    var body: some View {
        if let heartRate = state.heartRate {
            Label("\(heartRate)", systemImage: "heart.fill")
                .foregroundStyle(state.zone.map { Palette.zones[min(max($0, 1), 5) - 1] } ?? Palette.heart)
                .accessibilityLabel("\(heartRate) beats per minute" + (state.zone.map { ", zone \($0)" } ?? ""))
        }
    }
}

private struct RestLabel: View {
    let state: WorkoutActivityAttributes.ContentState
    var body: some View {
        if let end = state.restEndsAt, end > .now {
            Label { Text(timerInterval: Date.now...end, countsDown: true).monospacedDigit().frame(maxWidth: 52) } icon: { Image(systemName: "timer") }
        }
    }
}
