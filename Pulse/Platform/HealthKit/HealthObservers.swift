import HealthKit
import OSLog
import os
import PulseServices

/// Register synchronously on launch. Delivery availability and effective frequency vary by type.
final class HealthObservers {
    private static let log = Logger(subsystem: "Pulse", category: "health.observers")
    private var queries: [HKObserverQuery] = []
    private var enabling: Task<Void, Never>?

    func start(_ source: HealthKitSource, onChange: @escaping @Sendable () async -> Void) {
        guard queries.isEmpty else { return }
        let types = source.types.compactMap(\.sampleType)
        for type in types {
            let query = HKObserverQuery(sampleType: type, predicate: nil) { _, complete, error in
                guard error == nil else {
                    complete()
                    return
                }
                // HealthKit's escaping Objective-C completion lacks Sendable. Transfer it
                // directly into a lock so only one task can take it, then call outside the lock.
                let pending = OSAllocatedUnfairLock<HKObserverQueryCompletionHandler?>(uncheckedState: complete)
                let finish: @Sendable () -> Void = {
                    let callback = pending.withLockUnchecked { block in
                        defer { block = nil }
                        return block
                    }
                    callback?()
                }
                let timeout = Task {
                    try? await Task.sleep(for: .seconds(20))
                    finish()
                }
                Task {
                    await onChange()
                    finish()
                    timeout.cancel()
                }
            }
            queries.append(query)
            source.store.execute(query)
        }
        enabling = Task {
            for type in types {
                if Task.isCancelled { break }
                do {
                    try await source.store.enableBackgroundDelivery(for: type, frequency: .hourly)
                } catch {
                    Self.log.debug("Delivery unavailable for \(type.identifier, privacy: .public)")
                }
            }
        }
    }

    func stop(_ source: HealthKitSource) async {
        queries.forEach(source.store.stop)
        queries = []
        enabling?.cancel()
        await enabling?.value
        enabling = nil
    }
}
