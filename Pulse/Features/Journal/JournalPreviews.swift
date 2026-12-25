#if DEBUG
import PulseCore
import PulseStore
import SwiftUI

/// An empty in-memory store with the built-in questions.
@MainActor private func previewHistory() -> HistoryStore? {
    (try? PulseDatabase.inMemory()).map { HistoryStore(database: $0, now: { Date() }) }
}

#Preview("Journal") {
    if let history = previewHistory() {
        NavigationStack { JournalView() }.environment(history).environment(Router())
    }
}

#Preview("Today section") {
    if let history = previewHistory() {
        ScrollView { JournalTodaySection(day: history.today).padding() }
            .screenBackground().environment(history).environment(Router())
    }
}
#endif
