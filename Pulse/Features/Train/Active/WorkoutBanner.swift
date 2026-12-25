import PulseCore
import PulseServices
import SwiftUI

/// Keeps a minimised workout one tap away on every tab. Takes no space when there is none.
struct WorkoutBanner: View {
    @Environment(WorkoutController.self) private var workouts
    @Environment(Router.self) private var router

    var body: some View {
        Group {
            if let session = workouts.session {
                running(session)
            } else if let unfinished = workouts.unfinished {
                bar(symbol: unfinished.activity.symbolName, title: "Unfinished workout", hint: "Asks whether to finish or discard it") {
                    Text("From \(unfinished.start.formatted(.dateTime.weekday(.wide).hour().minute()))")
                } trailing: { review }
            } else if workouts.isUnreadable {
                bar(symbol: "exclamationmark.triangle", title: "Your last workout did not open", hint: "Asks whether to try again or discard it") {
                    Text("Still stored on this iPhone")
                } trailing: { review }
            }
        }
        .motionAware(value: workouts.isActive)
    }

    private var review: some View {
        Text("Review").font(.subheadline.weight(.semibold)).foregroundStyle(Palette.recovery).padding(.trailing, Space.l)
    }

    private func running(_ session: WorkoutSession) -> some View {
        bar(symbol: session.activity.symbolName, title: session.displayTitle, hint: "Opens the workout") {
            HStack(spacing: Space.s) {
                WorkoutClock(session: session) { Text($0) }
                if session.isPaused { Text("Paused").foregroundStyle(Palette.energy) } else { BannerReading() }
                if let rest = session.rest {
                    TimelineView(.periodic(from: rest.start, by: 1)) { Text("Rest \(MetricFormatter.clock(rest.remaining(at: $0.date).rounded(.up)))") }.foregroundStyle(Palette.strain)
                }
            }
        } trailing: {
            Button { session.isPaused ? workouts.resume() : workouts.pause() } label: {
                Image(systemName: session.isPaused ? "play.fill" : "pause.fill").font(.title3).foregroundStyle(Palette.textPrimary)
                    .frame(width: 56, height: 56).contentShape(.rect)
            }
            .buttonStyle(RowButtonStyle())
            .accessibilityLabel(session.isPaused ? "Resume workout" : "Pause workout")
        }
    }

    private func bar(symbol: String, title: String, hint: String, @ViewBuilder detail: () -> some View, @ViewBuilder trailing: () -> some View) -> some View {
        HStack(spacing: 0) {
            Button { router.showsActiveWorkout = true } label: {
                HStack(spacing: Space.m) {
                    Image(systemName: symbol).font(.body.weight(.semibold)).foregroundStyle(Palette.strain).frame(width: 28).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.textPrimary).lineLimit(1)
                        detail().font(.footnote.monospacedDigit()).foregroundStyle(Palette.textSecondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.leading, Space.l).frame(minHeight: 56).contentShape(.rect)
            }
            .buttonStyle(RowButtonStyle())
            .accessibilityElement(children: .combine)
            .accessibilityHint(hint)
            .accessibilityIdentifier("workout.banner")
            trailing()
        }
        .background(Palette.elevated, in: .rect(cornerRadius: Radius.card, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: Radius.card, style: .continuous).strokeBorder(Palette.hairline, lineWidth: 1) }
        .padding(.horizontal, Space.m).padding(.bottom, Space.s)
    }
}

private struct BannerReading: View {
    @Environment(LiveMonitor.self) private var live
    var body: some View {
        if let rate = live.heartRate { Text("\(Int(rate.rounded())) bpm") }
    }
}
