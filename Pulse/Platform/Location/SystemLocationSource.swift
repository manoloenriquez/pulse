import CoreLocation
import OSLog
import PulseCore

/// GPS through `CLLocationUpdate`. Asks for While Using access the first time an outdoor workout starts, and keeps
/// recording with the screen locked through a background activity session.
struct SystemLocationSource: WorkoutLocationSource {
    private static let log = Logger(subsystem: "Pulse", category: "location")

    func events(for activity: ActivityType) -> AsyncStream<WorkoutLocationEvent> {
        let (stream, continuation) = AsyncStream.makeStream(of: WorkoutLocationEvent.self)
        let task = Task {
            let service = CLServiceSession(authorization: .whenInUse)
            let background = CLBackgroundActivitySession()
            defer {
                background.invalidate()
                service.invalidate()
                continuation.finish()
            }
            continuation.yield(.status(.searching))
            do {
                for try await update in CLLocationUpdate.liveUpdates(.fitness) {
                    if Task.isCancelled { break }
                    if let status = Self.problem(in: update) { continuation.yield(.status(status)) }
                    guard let location = update.location, !update.accuracyLimited else { continue }
                    continuation.yield(.point(RoutePoint(location)))
                }
            } catch {
                Self.log.error("Location updates ended: \(error.localizedDescription, privacy: .public)")
                continuation.yield(.status(.unavailable))
            }
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }

    private static func problem(in update: CLLocationUpdate) -> WorkoutLocationStatus? {
        if update.authorizationDenied || update.authorizationDeniedGlobally || update.authorizationRestricted { return .denied }
        if update.accuracyLimited { return .approximate }
        if update.authorizationRequestInProgress || update.locationUnavailable { return .searching }
        return nil
    }
}

private extension RoutePoint {
    init(_ location: CLLocation) {
        self.init(timestamp: location.timestamp, latitude: location.coordinate.latitude, longitude: location.coordinate.longitude,
                  altitude: location.verticalAccuracy > 0 && location.verticalAccuracy <= 20 ? location.altitude : nil,
                  horizontalAccuracy: location.horizontalAccuracy, speed: location.speed >= 0 ? location.speed : nil)
    }
}
