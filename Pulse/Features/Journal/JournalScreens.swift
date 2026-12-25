import PulseCore
import SwiftUI

struct JournalView: View { var body: some View { Text("Journal") } }
struct JournalEntrySheet: View { let day: LocalDay; var body: some View { Text("Journal entry") } }
/// The Journal section of the Today screen.
struct JournalTodaySection: View { let day: LocalDay; var body: some View { Text("Journal") } }
