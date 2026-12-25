import Foundation
import OSLog
import PulseStore

/// Recomputes summaries when data changes: at once after an edit, at most once a minute while a sensor streams.
public actor SummaryRefresher {
    private static let log = Logger(subsystem: "Pulse", category: "summaries")

    private let database: PulseDatabase
    private let coordinator: RollupCoordinator
    private let streamingInterval: Duration
    private let editDelay: Duration
    private var scheduled: (task: Task<Void, Never>, isUrgent: Bool)?
    private var listener: Task<Void, Never>?

    public init(database: PulseDatabase, coordinator: RollupCoordinator, streamingInterval: Duration = .seconds(60),
                editDelay: Duration = .milliseconds(250)) {
        self.database = database
        self.coordinator = coordinator
        self.streamingInterval = streamingInterval
        self.editDelay = editDelay
    }

    deinit {
        listener?.cancel()
        scheduled?.task.cancel()
    }

    public func start() {
        guard listener == nil else { return }
        let changes = database.changes()
        listener = Task { [weak self] in
            for await domains in changes { await self?.changed(domains) }
        }
    }

    public func stop() {
        listener?.cancel()
        listener = nil
        scheduled?.task.cancel()
        scheduled = nil
    }

    private func changed(_ domains: Set<StoreDomain>) {
        // The engine's own output, and device bookkeeping, never change a result.
        let relevant = domains.subtracting([.summaries, .devices])
        guard !relevant.isEmpty else { return }
        let isUrgent = !relevant.isSubset(of: [.samples, .gaps])
        if let scheduled {
            guard isUrgent, !scheduled.isUrgent else { return }
            scheduled.task.cancel()
        }
        let delay = isUrgent ? editDelay : streamingInterval
        let task = Task { [weak self] in
            guard (try? await Task.sleep(for: delay)) != nil else { return }
            await self?.run()
        }
        scheduled = (task, isUrgent)
    }

    private func run() async {
        scheduled = nil
        do {
            try await coordinator.refresh()
        } catch is CancellationError {
        } catch {
            Self.log.error("Refresh failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}
