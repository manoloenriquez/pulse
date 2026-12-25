import SwiftUI
import WidgetKit

struct SnapshotEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot
    var isOutdated: Bool { snapshot.isOutdated(at: date) }
}

/// The app writes a snapshot and reloads timelines when something changes. The widget itself
/// computes nothing; it only schedules one extra entry for the end of the day to retire old values.
struct SnapshotProvider: TimelineProvider {
    func placeholder(in context: Context) -> SnapshotEntry { SnapshotEntry(date: .now, snapshot: .sample) }

    func getSnapshot(in context: Context, completion: @escaping (SnapshotEntry) -> Void) {
        let stored = WidgetSnapshotStore.read()
        completion(SnapshotEntry(date: .now, snapshot: stored ?? (context.isPreview ? .sample : .empty)))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<SnapshotEntry>) -> Void) {
        let snapshot = WidgetSnapshotStore.read() ?? .empty
        let now = Date()
        let end = snapshot.expiresAt.flatMap { $0 > now ? $0 : nil }
        let dates = [now] + (end.map { [$0] } ?? [])
        completion(Timeline(entries: dates.map { .init(date: $0, snapshot: snapshot) }, policy: .after((end ?? now).addingTimeInterval(1800))))
    }
}
