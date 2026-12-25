import PulseCore
import SwiftUI

struct JournalView: View {
    @Environment(HistoryStore.self) private var history
    @Environment(Router.self) private var router
    @State private var day: LocalDay?
    @State private var store = JournalStore()
    @State private var showsManage = false
    @State private var retry = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var shown: LocalDay { day ?? history.today }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: Space.xl) {
                    navigator
                    content
                    JournalMonthOverview(selected: shown) { picked in
                        day = picked
                        withAnimation(reduceMotion ? nil : .settle) { proxy.scrollTo("top", anchor: .top) }
                    }
                }
                .padding(Space.l)
                .id("top")
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .screenBackground()
        .navigationTitle("Journal")
        .toolbar {
            AppToolbar()
            ToolbarItem(placement: .topBarTrailing) {
                Button("Manage questions", systemImage: "slider.horizontal.3") { showsManage = true }
                    .accessibilityIdentifier("journal.manage")
            }
        }
        .keyboardDoneButton()
        .sheet(isPresented: $showsManage) { ManageQuestionsView() }
        .journalErrorAlert(store)
        .task(id: JournalQuery(day: shown, revision: history.revision, retry: retry)) {
            await store.load(day: shown, database: history.database, timeline: history.timeline)
        }
        .onAppear(perform: consumeRequestedDay)
        .onChange(of: router.requestedDay) { consumeRequestedDay() }
    }

    private var navigator: some View {
        DateNavigator(day: Binding(get: { shown }, set: { day = $0 == history.today ? nil : $0 }),
                      today: history.today, earliest: earliest)
            .frame(maxWidth: .infinity)
    }

    /// Past days stay editable even before anything was recorded.
    private var earliest: LocalDay { min(history.firstDay ?? history.today, history.today - 30) }

    @ViewBuilder private var content: some View {
        if store.day == shown {
            JournalForm(store: store, day: shown) { showsManage = true }
        } else if store.loadFailed {
            ErrorState(title: "Journal not loaded", message: "Your answers are safe on this iPhone.") { retry += 1 }
        } else {
            LoadingState()
        }
    }

    private func consumeRequestedDay() {
        guard let requested = router.requestedDay else { return }
        day = requested >= history.today ? nil : requested
        router.requestedDay = nil
    }
}

nonisolated struct JournalQuery: Hashable {
    let day: LocalDay
    let revision: Int
    var retry = 0
}

/// The same entry form, presented over another screen.
struct JournalEntrySheet: View {
    let day: LocalDay
    @Environment(HistoryStore.self) private var history
    @Environment(\.dismiss) private var dismiss
    @State private var store = JournalStore()
    @State private var showsManage = false

    var body: some View {
        NavigationStack {
            ScrollView {
                Group {
                    if store.day == day {
                        JournalForm(store: store, day: day) { showsManage = true }
                    } else if store.loadFailed {
                        ErrorState(title: "Journal not loaded", message: "Close this and try again.")
                    } else {
                        LoadingState()
                    }
                }
                .padding(Space.l)
            }
            .scrollDismissesKeyboard(.interactively)
            .screenBackground()
            .navigationTitle("Journal, \(DateNavigator.title(day, today: history.today).lowercasedIfRelative)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .keyboardDoneButton()
            .sheet(isPresented: $showsManage) { ManageQuestionsView() }
            .journalErrorAlert(store)
        }
        .task(id: history.revision) {
            await store.load(day: day, database: history.database, timeline: history.timeline)
        }
    }
}

private extension String {
    var lowercasedIfRelative: String { self == "Today" || self == "Yesterday" ? lowercased() : self }
}
