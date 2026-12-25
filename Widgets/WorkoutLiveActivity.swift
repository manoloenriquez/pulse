import ActivityKit
import SwiftUI
import WidgetKit

/// The running workout on the Lock Screen and in the Dynamic Island.
struct WorkoutLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: WorkoutActivityAttributes.self) { context in
            LockScreenWorkout(attributes: context.attributes, state: context.state, isStale: context.isStale)
                .activityBackgroundTint(Palette.background)
                .activitySystemActionForegroundColor(Palette.textPrimary)
                .widgetURL(Self.link)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    ActivityTimer(state: context.state).font(.system(.title, weight: .semibold).width(.expanded).monospacedDigit())
                        .lineLimit(1).minimumScaleFactor(0.6).padding(.leading, 6)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Group {
                        if context.state.pausedElapsed != nil { PausedLabel() } else { HeartRateLabel(state: context.state, isStale: context.isStale) }
                    }
                    .font(.title3.weight(.semibold).monospacedDigit()).padding(.trailing, 6)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    ActivityFooter(title: context.attributes.title, state: context.state).font(.subheadline).foregroundStyle(.secondary).padding(.horizontal, 6)
                }
            } compactLeading: {
                Image(systemName: context.state.pausedElapsed == nil ? context.attributes.symbolName : "pause.fill")
                    .foregroundStyle(context.state.pausedElapsed == nil ? Palette.strain : Palette.energy)
                    .accessibilityLabel(context.state.pausedElapsed == nil ? context.attributes.title : "\(context.attributes.title), paused")
            } compactTrailing: {
                // A rest is what someone looks for between sets; otherwise the clock.
                Group {
                    if let rest = context.state.rest(at: .now) {
                        Text(timerInterval: rest, countsDown: true).foregroundStyle(Palette.strain)
                    } else { ActivityTimer(state: context.state) }
                }
                .font(.caption.weight(.semibold).monospacedDigit()).multilineTextAlignment(.trailing).frame(maxWidth: 52)
            } minimal: {
                Image(systemName: context.attributes.symbolName).foregroundStyle(Palette.strain)
            }
            .widgetURL(Self.link)
        }
    }

    private static let link = URL(string: "pulse://workout/active")
}

private struct LockScreenWorkout: View {
    let attributes: WorkoutActivityAttributes
    let state: WorkoutActivityAttributes.ContentState
    let isStale: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(attributes.title, systemImage: attributes.symbolName)
                    .font(.subheadline.weight(.semibold)).foregroundStyle(Palette.textSecondary).lineLimit(1)
                Spacer()
                if state.pausedElapsed != nil { PausedLabel().font(.subheadline.weight(.semibold)) }
            }
            HStack(alignment: .firstTextBaseline) {
                ActivityTimer(state: state).font(.system(.largeTitle, weight: .semibold).width(.expanded).monospacedDigit())
                    .lineLimit(1).minimumScaleFactor(0.6)
                Spacer()
                HeartRateLabel(state: state, isStale: isStale).font(.title2.weight(.semibold).monospacedDigit())
            }
            if state.detail != nil || state.restEndsAt != nil {
                ActivityFooter(title: nil, state: state).font(.subheadline).foregroundStyle(Palette.textSecondary)
            }
        }
        .foregroundStyle(Palette.textPrimary)
        .padding(16)
    }
}

private struct ActivityFooter: View {
    let title: String?
    let state: WorkoutActivityAttributes.ContentState
    var body: some View {
        HStack {
            if let text = state.detail ?? title { Text(text).lineLimit(1) }
            Spacer(minLength: 8)
            if let rest = state.rest(at: .now) {
                HStack(spacing: 4) {
                    Text("Rest")
                    Text(timerInterval: rest, countsDown: true).monospacedDigit().multilineTextAlignment(.trailing).frame(maxWidth: 48)
                }
                .foregroundStyle(Palette.strain).fontWeight(.semibold)
            }
        }
    }
}

private struct PausedLabel: View {
    var body: some View { Text("Paused").foregroundStyle(Palette.energy) }
}

/// Counts on its own through the system timer text, so no updates are spent on the clock.
private struct ActivityTimer: View {
    let state: WorkoutActivityAttributes.ContentState
    var body: some View {
        if let paused = state.pausedElapsed {
            Text(Duration.seconds(Int(paused)).formatted(.time(pattern: paused >= 3600 ? .hourMinuteSecond : .minuteSecond)))
        } else {
            Text(timerInterval: state.timerStart...state.timerStart.addingTimeInterval(24 * 3600), countsDown: false)
        }
    }
}

/// Only a recent reading is shown. Once iOS marks the activity as stale the number goes away.
private struct HeartRateLabel: View {
    let state: WorkoutActivityAttributes.ContentState
    let isStale: Bool
    var body: some View {
        if let heartRate = state.heartRate, !isStale {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Image(systemName: "heart.fill").font(.footnote).foregroundStyle(state.zone.map { Palette.zones[min(max($0, 1), 5) - 1] } ?? Palette.heart)
                Text("\(heartRate)")
                if let zone = state.zone { Text("Z\(zone)").font(.footnote.weight(.semibold)).foregroundStyle(Palette.textSecondary) }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(heartRate) beats per minute" + (state.zone.map { ", zone \($0)" } ?? ""))
        }
    }
}

#if DEBUG
private extension WorkoutActivityAttributes.ContentState {
    static let running = Self(timerStart: .now.addingTimeInterval(-1_512), heartRate: 152, zone: 3, detail: "4.31 km")
    static let resting = Self(timerStart: .now.addingTimeInterval(-1_020), heartRate: 118, zone: 1, detail: "Set 5 of 14, Bench Press",
                              restStartedAt: .now, restEndsAt: .now.addingTimeInterval(130))
    static let paused = Self(timerStart: .now, pausedElapsed: 1_512, detail: "4.31 km")
}

#Preview("Lock Screen", as: .content, using: WorkoutActivityAttributes(title: "Outdoor run", symbolName: "figure.run")) {
    WorkoutLiveActivity()
} contentStates: {
    WorkoutActivityAttributes.ContentState.running
    WorkoutActivityAttributes.ContentState.resting
    WorkoutActivityAttributes.ContentState.paused
}

#Preview("Island", as: .dynamicIsland(.expanded), using: WorkoutActivityAttributes(title: "Push", symbolName: "dumbbell")) {
    WorkoutLiveActivity()
} contentStates: {
    WorkoutActivityAttributes.ContentState.resting
}
#endif
