import PulseCore
import PulseDevices
import PulseMetrics
import SwiftUI

/// Three quiet minutes that give one comparable HRV value while awake.
struct MorningHRVView: View {
    private enum Phase: Equatable { case ready, measuring(since: Date), saved(HRVReading), failed(String) }

    static let duration: TimeInterval = 180

    @Environment(\.dismiss) private var dismiss
    @Environment(LiveMonitor.self) private var live
    @Environment(HistoryStore.self) private var history
    @Environment(\.services) private var services
    @Environment(Router.self) private var router
    @State private var phase = Phase.ready
    @State private var measurement: Task<Void, Never>?

    private var hasIntervals: Bool { live.snapshot.device?.capabilities.contains(.heartbeatIntervals) == true }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: Space.xl) {
                    switch phase {
                    case .ready: ready
                    case .measuring(let start): measuring(start)
                    case .saved(let reading): result(reading)
                    case .failed(let message): ErrorState(title: "No usable measurement", message: message) { begin() }
                    }
                }
                .padding(Space.l).frame(maxWidth: .infinity)
            }
            .screenBackground()
            .navigationTitle("Morning HRV").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(isMeasuring ? "Cancel" : "Close") { dismiss() } } }
        }
        .interactiveDismissDisabled(isMeasuring)
        .onDisappear { measurement?.cancel() }
        .onChange(of: isMeasuring, initial: false) { _, on in UIApplication.shared.isIdleTimerDisabled = on }
        .sensoryFeedback(trigger: phase) { _, new in
            if case .saved = new { .success } else if case .failed = new { .error } else { nil }
        }
    }

    private var isMeasuring: Bool { if case .measuring = phase { true } else { false } }

    @ViewBuilder private var ready: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            Text("Do this right after waking, before coffee, always in the same position. Sit or lie still and breathe normally for three minutes.")
                .font(.body).foregroundStyle(Palette.textSecondary)
            if live.heartRate == nil {
                Text(live.snapshot.statusText + ". A measurement needs a live sensor.").font(.subheadline).foregroundStyle(Palette.textPrimary)
                PrimaryActionButton("Connect a sensor") {
                    dismiss()
                    router.sheet = .device
                }
            } else if !hasIntervals {
                Text("This sensor has not sent heartbeat intervals, which HRV needs. Chest straps and many bands send them.")
                    .font(.subheadline).foregroundStyle(Palette.textPrimary)
            } else {
                PrimaryActionButton("Start") { begin() }.accessibilityIdentifier("hrv.start")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func measuring(_ start: Date) -> some View {
        TimelineView(.periodic(from: start, by: 1)) { context in
            let elapsed = min(context.date.timeIntervalSince(start), Self.duration)
            VStack(spacing: Space.xl) {
                MetricRing(value: elapsed / Self.duration * 100, color: Palette.recovery) {
                    VStack(spacing: Space.xs) {
                        Text(MetricFormatter.clock(Self.duration - elapsed)).font(.metric(.largeTitle)).foregroundStyle(Palette.textPrimary)
                        if let bpm = live.heartRate { Text("\(Int(bpm.rounded())) bpm").font(.subheadline.monospacedDigit()).foregroundStyle(Palette.textSecondary) }
                    }
                }
                .frame(maxWidth: 240)
                Text(live.heartRate == nil ? "Waiting for your sensor" : "Stay still and breathe normally").font(.body).foregroundStyle(Palette.textSecondary)
            }
        }
    }

    private func result(_ reading: HRVReading) -> some View {
        VStack(alignment: .leading, spacing: Space.xl) {
            MetricHeadline(metric: .hrvMorning, value: reading.rmssd, baseline: history.summary(for: history.today)?.baselines[.hrvMorning],
                           note: "Saved. Compare it only with your other morning measurements, never with overnight values.")
            Text("\(reading.validPairs) heartbeat pairs used, \(Int((reading.artifactFraction * 100).rounded()))% left out as irregular.")
                .font(.footnote).foregroundStyle(Palette.textSecondary)
            PrimaryActionButton("Done") { dismiss() }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func begin() {
        guard let services else { return }
        let start = Date()
        phase = .measuring(since: start)
        measurement?.cancel()
        measurement = Task {
            let updates = live.provider.updates()
            // Collects until the deadline; the final flush hands out intervals still being gathered.
            let collector = Task { () -> [RRRun] in
                var runs: [RRRun] = []
                for await update in updates {
                    if case .heartbeatIntervals(let run) = update { runs.append(run) }
                }
                return runs
            }
            await withTaskCancellationHandler {
                await live.provider.flush()
                try? await Task.sleep(for: .seconds(Self.duration))
                await live.provider.flush()
                try? await Task.sleep(for: .milliseconds(200))
                collector.cancel()
            } onCancel: { collector.cancel() }
            // Runs already in progress when the measurement began are left out.
            let runs = await collector.value.filter { $0.start >= start.addingTimeInterval(-2) }
            guard !Task.isCancelled else { return }
            await finish(runs, services)
        }
    }

    private func finish(_ runs: [RRRun], _ services: AppServices) async {
        guard let device = live.snapshot.device, let reading = HRVAnalyzer.morning(runs: runs) else {
            phase = .failed("Too few clean heartbeats arrived. Check that the sensor sits snugly, stay still and try again.")
            return
        }
        do {
            try await services.database.upsert(source: device.source)
            try await services.database.upsert(quantities: [
                QuantitySample(kind: .hrvRMSSD, start: runs.first?.start ?? Date(), end: runs.last?.end ?? Date(), value: reading.rmssd,
                               sourceID: device.sourceID, origin: services.isDemo ? .simulation : .derived, context: .morning),
            ])
            phase = .saved(reading)
        } catch { phase = .failed("The measurement could not be saved. Try again.") }
    }
}
