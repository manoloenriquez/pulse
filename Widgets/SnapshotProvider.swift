import SwiftUI
import WidgetKit

struct SnapshotEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot
    /// True once the calendar day has moved past the snapshot, so yesterday's score is never shown as today's.
    var isOutdated: Bool {
        guard snapshot.updatedAt != .distantPast else { return false }
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
        return snapshot.day != String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}

/// The app writes a snapshot and reloads timelines when something changes. The widget itself
/// computes nothing; it only schedules one extra entry at midnight to retire old values.
struct SnapshotProvider: TimelineProvider {
    func placeholder(in context: Context) -> SnapshotEntry { SnapshotEntry(date: .now, snapshot: .sample) }

    func getSnapshot(in context: Context, completion: @escaping (SnapshotEntry) -> Void) {
        let stored = WidgetSnapshotStore.read()
        completion(SnapshotEntry(date: .now, snapshot: stored ?? (context.isPreview ? .sample : .empty)))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<SnapshotEntry>) -> Void) {
        let snapshot = WidgetSnapshotStore.read() ?? .empty
        let now = Date()
        let midnight = Calendar.current.nextDate(after: now, matching: DateComponents(hour: 0), matchingPolicy: .nextTime) ?? now.addingTimeInterval(86_400)
        completion(Timeline(entries: [.init(date: now, snapshot: snapshot), .init(date: midnight, snapshot: snapshot)],
                            policy: .after(midnight.addingTimeInterval(1800))))
    }
}
