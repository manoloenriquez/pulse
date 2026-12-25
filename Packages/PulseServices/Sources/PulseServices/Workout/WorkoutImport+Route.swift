import Foundation
import PulseCore
import PulseStore

extension WorkoutImport {
    /// Fills in what the file did not state but its route shows. What the watch measured itself stays, except in downhill
    /// sports: there Pulse counts only the way down, and many watches add the lifts to the distance.
    public mutating func describeRoute() {
        guard route.count > 1 else { return }
        var described = workout
        RouteTrack(stored: route, start: workout.start, pauses: workout.pauses, activity: workout.activity).describe(&described)
        if workout.activity.profile.isDownhill, described[.runs] != nil {
            workout = described
        } else {
            workout.fillGaps(from: described)
        }
    }
}
