import Foundation
import PulseCore
import Testing
@testable import PulseDevices

@Suite struct LinkedProviderTests {
    private let watch = WearableDevice(id: UUID(), name: "Apple Watch", kind: .appleWatch, capabilities: [.liveHeartRate])

    private func sample(_ bpm: Double, at date: Date) -> HeartRateSample {
        HeartRateSample(timestamp: date, bpm: bpm, sourceID: SourceID("watch"), origin: .healthKitImport)
    }

    /// Everything up to the marker of a flush.
    private func collect(_ provider: LinkedWearableProvider, _ updates: AsyncStream<WearableUpdate>) async -> [WearableUpdate] {
        let marker = UUID()
        await provider.flush(marker)
        var result: [WearableUpdate] = []
        for await update in updates {
            if update == .flushed(marker) { break }
            result.append(update)
        }
        return result
    }

    private func rates(_ updates: [WearableUpdate], from source: SourceID) -> [Double] {
        updates.compactMap { if case .heartRate(let sample) = $0, sample.sourceID == source { sample.bpm } else { nil } }
    }

    @Test func `a watch is the live source while nothing else is`() async {
        let provider = LinkedWearableProvider(base: SimulatedWearableProvider(pace: .manual))
        let updates = provider.updates()
        await provider.receive(sample(90, at: .now))
        await provider.link(watch)
        #expect(await provider.snapshot().connection == .connected)
        await provider.receive(sample(120, at: .now))
        let live = await provider.snapshot()
        #expect(live.connection == .receiving && live.freshness == .live && live.device?.kind == .appleWatch)
        #expect(rates(await collect(provider, updates), from: SourceID("watch")) == [120])
        await provider.unlink()
        #expect(await provider.snapshot().device == nil)
    }

    @Test func `readings that arrive late are kept but are not live`() async {
        let provider = LinkedWearableProvider(base: SimulatedWearableProvider(pace: .manual))
        let updates = provider.updates()
        await provider.link(watch)
        await provider.receive(sample(120, at: .now - 120))
        #expect(await provider.snapshot().freshness == .none)
        #expect(rates(await collect(provider, updates), from: SourceID("watch")) == [120])
    }

    @Test func `a sensor that is sending wins`() async {
        let base = SimulatedWearableProvider(scenario: .steady, pace: .manual)
        let provider = LinkedWearableProvider(base: base)
        let updates = provider.updates()
        await provider.connect(to: base.deviceID)
        await base.advance(by: 30)
        // Everything the sensor sent has passed once the marker is through.
        _ = await collect(provider, updates)
        await provider.link(watch)
        let later = provider.updates()
        await provider.receive(sample(120, at: .now))
        #expect(await provider.snapshot().device?.kind == .simulated)
        #expect(rates(await collect(provider, later), from: SourceID("watch")).isEmpty)
    }
}
