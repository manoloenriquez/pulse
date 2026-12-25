import CoreLocation
import HealthKit
import PulseCore
import PulseServices

nonisolated extension HealthWorkout {
    init(_ workout: HKWorkout) {
        let kind = workout.workoutActivityType
        let brand = workout.metadata?[HKMetadataKeyWorkoutBrandName] as? String
        let isIndoor = workout.metadata?[HKMetadataKeyIndoorWorkout] as? Bool == true
        let isOpenWater = workout.metadata?[HKMetadataKeySwimmingLocationType] as? Int == HKWorkoutSwimmingLocationType.openWater.rawValue
        var activity = kind.activity
        switch activity {
        case .outdoorRun where isIndoor: activity = .indoorRun
        case .cycling where isIndoor: activity = .indoorCycling
        case .swimming where isOpenWater: activity = .openWaterSwimming
        case .custom where brand?.localizedCaseInsensitiveContains("padel") == true: activity = .padel
        default: break
        }
        // Written by Pulse on the watch. Only a closer description of the same thing counts.
        if let raw = workout.metadata?[PulseMetadata.activity] as? String, let exact = ActivityType(rawValue: raw), exact.healthActivity == kind { activity = exact }
        self.init(activity: activity)
        originalID = (workout.metadata?[PulseMetadata.workoutID] as? String).flatMap(UUID.init)
        if activity == .custom { title = brand ?? kind.otherTitle ?? "Other workout" }
        events = (workout.workoutEvents ?? []).sorted { $0.dateInterval.start < $1.dateInterval.start }.compactMap {
            switch $0.type {
            case .pause, .motionPaused: .pause($0.dateInterval.start)
            case .resume, .motionResumed: .resume($0.dateInterval.start)
            default: nil
            }
        }
        func sum(_ type: HKQuantityTypeIdentifier, _ unit: HKUnit) -> Double? {
            workout.statistics(for: HKQuantityType(type))?.sumQuantity()?.doubleValue(for: unit)
        }
        func metadata(_ key: String, _ unit: HKUnit) -> Double? {
            guard let quantity = workout.metadata?[key] as? HKQuantity, quantity.is(compatibleWith: unit) else { return nil }
            return quantity.doubleValue(for: unit)
        }
        distanceMeters = sum(activity.healthDistance ?? .distanceWalkingRunning, .meter()) ?? workout.totalDistance?.doubleValue(for: .meter())
        activeEnergyKilocalories = sum(.activeEnergyBurned, .kilocalorie())
        let hr = workout.statistics(for: HKQuantityType(.heartRate))
        averageHeartRate = hr?.averageQuantity()?.doubleValue(for: CanonicalUnit.beatsPerMinute.healthUnit)
        maximumHeartRate = hr?.maximumQuantity()?.doubleValue(for: CanonicalUnit.beatsPerMinute.healthUnit)
        // On the slopes the way up is a lift ride.
        if !activity.profile.isDownhill { elevationGainMeters = metadata(HKMetadataKeyElevationAscended, .meter()) }

        let perMinute = HKUnit.count().unitDivided(by: .minute()), speed = HKUnit.meter().unitDivided(by: .second())
        func average(_ type: HKQuantityTypeIdentifier, _ unit: HKUnit) -> Double? {
            workout.statistics(for: HKQuantityType(type))?.averageQuantity()?.doubleValue(for: unit)
        }
        for metric in activity.profile.metrics {
            let value: Double? = switch metric {
            case .steps: sum(.stepCount, .count())
            case .averageCadence:
                activity.profile.countsSteps && workout.duration >= 60 ? sum(.stepCount, .count()).map { $0 / (workout.duration / 60) } : nil
            case .cyclingCadence: average(.cyclingCadence, perMinute)
            case .averagePower: average(activity.family == "cycling" ? .cyclingPower : .runningPower, .watt())
            case .maximumSpeed: metadata(HKMetadataKeyMaximumSpeed, speed)
            case .elevationLoss: metadata(HKMetadataKeyElevationDescended, .meter())
            case .strokes: activity.family == "swimming" ? sum(.swimmingStrokeCount, .count()) : nil
            case .poolLength: metadata(HKMetadataKeyLapLength, .meter())
            case .lengths:
                // In a pool of known length every lap event is one length.
                metadata(HKMetadataKeyLapLength, .meter()).map { _ in Double((workout.workoutEvents ?? []).count { $0.type == .lap }) }
            case .floors: sum(.flightsClimbed, .count())
            default: nil
            }
            if let value, value > 0 { details[metric] = value }
        }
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
                var isFirst = !points.isEmpty
                for try await location in HKWorkoutRouteQueryDescriptor(route).results(for: store) {
                    try Task.checkCancellation()
                    guard location.horizontalAccuracy >= 0 else { continue }
                    points.append(RoutePoint(timestamp: location.timestamp, latitude: location.coordinate.latitude,
                                             longitude: location.coordinate.longitude,
                                             altitude: location.verticalAccuracy >= 0 ? location.altitude : nil,
                                             horizontalAccuracy: location.horizontalAccuracy,
                                             speed: location.speed >= 0 ? location.speed : nil,
                                             startsSegment: isFirst ? true : nil))
                    isFirst = false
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

        let config = HKWorkoutConfiguration(workout.activity)
        if workout.activity.family == "swimming" { config.swimmingLocationType = workout.activity == .openWaterSwimming ? .openWater : .pool }
        if workout.activity == .swimming, let length = workout[.poolLength] { config.lapLength = HKQuantity(unit: .meter(), doubleValue: length) }
        let builder = HKWorkoutBuilder(healthStore: store, configuration: config, device: .local())
        try await builder.beginCollection(at: workout.start)
        do {
            var metadata: [String: Any] = [HKMetadataKeySyncIdentifier: key, HKMetadataKeySyncVersion: 1, HKMetadataKeyTimeZone: workout.timeZoneIdentifier]
            // Apple Health has no padel. The name travels along, and Pulse and others can show it.
            if workout.activity == .padel { metadata[HKMetadataKeyWorkoutBrandName] = workout.activity.title }
            if let climb = workout.elevationGainMeters { metadata[HKMetadataKeyElevationAscended] = HKQuantity(unit: .meter(), doubleValue: climb) }
            if let fall = workout[.elevationLoss] { metadata[HKMetadataKeyElevationDescended] = HKQuantity(unit: .meter(), doubleValue: fall) }
            if let top = workout[.maximumSpeed] { metadata[HKMetadataKeyMaximumSpeed] = HKQuantity(unit: .meter().unitDivided(by: .second()), doubleValue: top) }
            try await builder.addMetadata(metadata)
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
            if let type = workout.activity.healthDistance { try await add(workout.distanceMeters, .meter(), as: type, name: "distance") }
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

private nonisolated extension HKWorkoutActivityType {
    /// The name of something Pulse has no activity for.
    var otherTitle: String? {
        switch self {
        case .americanFootball: "American football"
        case .archery: "Archery"
        case .australianFootball: "Australian football"
        case .barre: "Barre"
        case .baseball: "Baseball"
        case .bowling: "Bowling"
        case .cricket: "Cricket"
        case .curling: "Curling"
        case .discSports: "Disc sports"
        case .equestrianSports: "Horse riding"
        case .fencing: "Fencing"
        case .fishing: "Fishing"
        case .fitnessGaming: "Fitness gaming"
        case .gymnastics: "Gymnastics"
        case .handball: "Handball"
        case .handCycling: "Hand cycling"
        case .hockey: "Hockey"
        case .lacrosse: "Lacrosse"
        case .mindAndBody: "Mind and body"
        case .racquetball: "Racquetball"
        case .rugby: "Rugby"
        case .sailing: "Sailing"
        case .snowSports: "Snow sports"
        case .softball: "Softball"
        case .stepTraining: "Step training"
        case .swimBikeRun: "Multisport"
        case .taiChi: "Tai chi"
        case .trackAndField: "Track and field"
        case .underwaterDiving: "Diving"
        case .waterFitness: "Water fitness"
        case .waterPolo: "Water polo"
        case .waterSports: "Water sports"
        case .wheelchairRunPace, .wheelchairWalkPace: "Wheelchair"
        default: nil
        }
    }
}
