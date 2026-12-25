import Foundation
import PulseCore

/// A workout of this iPhone that an Apple Watch was asked to join. Kept on disk until the watch knows how it ended and has said
/// what became of its copy in Apple Health, because the link can be missing at any of these moments.
struct SharedWorkout: Codable, Hashable, Identifiable {
    let id: UUID
    let activity: ActivityType
    let start: Date
    var hasJoined = false
    var end: Date?
    var isDiscarded = false
    /// `nil` until the watch has reported.
    var copy: WatchMessage.Copy?
    /// The watch ended it, and the record here has not been closed yet.
    var endOnWatch: Date?

    /// Marks a workout whose copy in Apple Health belongs to the watch, but is not known. It stays if the watch cannot tell:
    /// a workout too many in Apple Health would be worse than one whose copy Pulse does not know.
    static let unknownCopy = "watch"

    /// What the workout notes about its copy in Apple Health. `nil` leaves saving it to the iPhone.
    var healthKitID: String? {
        guard hasJoined else { return nil }
        return switch copy {
        case nil: Self.unknownCopy
        case .saved(let id): id?.uuidString ?? Self.unknownCopy
        case .failed: nil
        }
    }
}
