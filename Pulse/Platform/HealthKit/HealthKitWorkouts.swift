import CoreLocation
import HealthKit
import PulseCore
import PulseServices

nonisolated extension HealthWorkout {
    init(_ workout: HKWorkout) {
        let indoor = workout.metadata?[HKMetadataKeyIndoorWorkout] as? Bool == true
        let activity: ActivityType = switch workout.workoutActivityType {
        case .traditionalStrengthTraining, .functionalStrengthTraining, .coreTraining: .strength
        case .running: indoor ? .indoorRun : .outdoorRun
        case .walking: .walk
        case .cycling: .cycling
        case .hiking: .hiking
        case .golf: .golf
        case .swimming: .swimming
        case .highIntensityIntervalTraining: .hiit
        case .flexibility, .cooldown: .mobility
        case .yoga: .yoga
        case .mixedCardio, .crossTraining, .elliptical, .stairClimbing, .rowing: .cardio
        default: .custom
        }
        self.init(activity: activity)
        if activity == .custom {
            title = switch workout.workoutActivityType {
            case .basketball: "Basketball"
            case .tennis: "Tennis"
            case .soccer: "Soccer"
            case .pilates: "Pilates"
            case .boxing: "Boxing"
            case .pickleball: "Pickleball"
            default: workout.metadata?[HKMetadataKeyWorkoutBrandName] as? String ?? "Other workout"
            }
        }
        events = (workout.workoutEvents ?? []).sorted { $0.dateInterval.start < $1.dateInterval.start }.compactMap {
            switch $0.type {
            case .pause, .motionPaused: .pause($0.dateInterval.start)
            case .resume, .motionResumed: .resume($0.dateInterval.start)
            default: nil
            }
        }
        let distance: HKQuantityTypeIdentifier = switch workout.workoutActivityType {
        case .cycling: .distanceCycling
        case .swimming: .distanceSwimming
        case .rowing: .distanceRowing
        default: .distanceWalkingRunning
        }
        distanceMeters = workout.statistics(for: HKQuantityType(distance))?.sumQuantity()?.doubleValue(for: .meter())
            ?? workout.totalDistance?.doubleValue(for: .meter())
        activeEnergyKilocalories = workout.statistics(for: HKQuantityType(.activeEnergyBurned))?
            .sumQuantity()?.doubleValue(for: .kilocalorie())
        let hr = workout.statistics(for: HKQuantityType(.heartRate))
        averageHeartRate = hr?.averageQuantity()?.doubleValue(for: CanonicalUnit.beatsPerMinute.healthUnit)
        maximumHeartRate = hr?.maximumQuantity()?.doubleValue(for: CanonicalUnit.beatsPerMinute.healthUnit)
        elevationGainMeters = (workout.metadata?[HKMetadataKeyElevationAscended] as? HKQuantity)?.doubleValue(for: .meter())
    }
}

nonisolated extension HealthKitSource {
    func route(for id: UUID, limit: Int) async throws -> [RoutePoint] {
        do {
            let lookup = HKSampleQueryDescriptor(predicates: [.workout(HKQuery.predicateForObject(with: id))],
                                                 sortDescriptors: [], limit: 1)
            guard let workout = try await lookup.result(for: store).first else { return [] }
            let query = HKSampleQueryDescriptor(predicates: [.workoutRoute(HKQuery.predicateForObjects(from: workout))],
                                                sortDescriptors: [SortDescriptor(\.startDate)], limit: 8)
            var points: [RoutePoint] = []
            for route in try await query.result(for: store) where route.sourceRevision.source.bundleIdentifier != bundleID {
                for try await location in HKWorkoutRouteQueryDescriptor(route).results(for: store) {
                    try Task.checkCancellation()
                    guard location.horizontalAccuracy >= 0 else { continue }
                    points.append(RoutePoint(timestamp: location.timestamp, latitude: location.coordinate.latitude,
                                             longitude: location.coordinate.longitude,
                                             altitude: location.verticalAccuracy >= 0 ? location.altitude : nil,
                                             horizontalAccuracy: location.horizontalAccuracy,
                                             speed: location.speed >= 0 ? location.speed : nil))
                    if points.count >= limit { return points }
                }
            }
            return points
        } catch HKError.errorDatabaseInaccessible { throw HealthSyncError.locked }
    }

    func canShareWorkouts() async -> Bool {
        store.authorizationStatus(for: HKObjectType.workoutType()) == .sharingAuthorized
    }

    func save(_ workout: Workout, route: [RoutePoint]) async throws -> UUID {
        let key = "pulse.workout." + workout.id.uuidString
        // Recover the saved UUID if the app terminated between finishWorkout and the local save.
        let predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            HKQuery.predicateForObjects(from: HKSource.default()),
            HKQuery.predicateForObjects(withMetadataKey: HKMetadataKeySyncIdentifier, allowedValues: [key]),
        ])
        let lookup = HKSampleQueryDescriptor(predicates: [.workout(predicate)], sortDescriptors: [], limit: 1)
        if let existing = try await lookup.result(for: store).first { return existing.uuid }

        let config = HKWorkoutConfiguration()
        config.activityType = workout.activity.healthActivity
        if workout.activity == .indoorRun { config.locationType = .indoor }
        if workout.activity.supportsRoute { config.locationType = .outdoor }
        let builder = HKWorkoutBuilder(healthStore: store, configuration: config, device: .local())
        try await builder.beginCollection(at: workout.start)
        do {
            try await builder.addMetadata([HKMetadataKeySyncIdentifier: key, HKMetadataKeySyncVersion: 1,
                                           HKMetadataKeyTimeZone: workout.timeZoneIdentifier])
            let events = workout.pauses.flatMap { pause in
                [HKWorkoutEvent(type: .pause, dateInterval: DateInterval(start: pause.start, duration: 0), metadata: nil),
                 HKWorkoutEvent(type: .resume, dateInterval: DateInterval(start: pause.end, duration: 0), metadata: nil)]
            }
            if !events.isEmpty { try await builder.addWorkoutEvents(events) }
            func add(_ value: Double?, _ unit: HKUnit, as identifier: HKQuantityTypeIdentifier, name: String) async throws {
                let type = HKQuantityType(identifier)
                guard let value, value.isFinite, value > 0, store.authorizationStatus(for: type) == .sharingAuthorized else { return }
                let sample = HKQuantitySample(type: type, quantity: HKQuantity(unit: unit, doubleValue: value), start: workout.start, end: workout.end,
                                              metadata: [HKMetadataKeySyncIdentifier: key + "." + name, HKMetadataKeySyncVersion: 1])
                try await builder.addSamples([sample])
            }
            try await add(workout.activeEnergyKilocalories, .kilocalorie(), as: .activeEnergyBurned, name: "energy")
            switch workout.activity {
            case .outdoorRun, .indoorRun, .walk, .hiking: try await add(workout.distanceMeters, .meter(), as: .distanceWalkingRunning, name: "distance")
            case .cycling: try await add(workout.distanceMeters, .meter(), as: .distanceCycling, name: "distance")
            default: break
            }
            let routeType = HKSeriesType.workoutRoute()
            if !route.isEmpty, store.authorizationStatus(for: routeType) == .sharingAuthorized,
               let series = builder.seriesBuilder(for: routeType) as? HKWorkoutRouteBuilder {
                for offset in stride(from: 0, to: route.count, by: 500) {
                    try await series.insertRouteData(route[offset...].prefix(500).map { point in
                        CLLocation(coordinate: CLLocationCoordinate2D(latitude: point.latitude, longitude: point.longitude),
                                   altitude: point.altitude ?? 0, horizontalAccuracy: point.horizontalAccuracy,
                                   verticalAccuracy: point.altitude == nil ? -1 : point.horizontalAccuracy,
                                   course: -1, speed: point.speed ?? -1, timestamp: point.timestamp)
                    })
                }
            }
            try await builder.endCollection(at: workout.end)
            guard let saved = try await builder.finishWorkout() else { throw HealthSyncError.exportFailed }
            return saved.uuid
        } catch {
            builder.discardWorkout()
            throw error
        }
    }
}

private nonisolated extension ActivityType {
    var healthActivity: HKWorkoutActivityType {
        switch self {
        case .strength: .traditionalStrengthTraining
        case .outdoorRun, .indoorRun: .running
        case .walk: .walking
        case .cycling: .cycling
        case .hiking: .hiking
        case .golf: .golf
        case .swimming: .swimming
        case .hiit: .highIntensityIntervalTraining
        case .mobility: .flexibility
        case .yoga: .yoga
        case .cardio: .mixedCardio
        case .custom: .other
        }
    }
}
