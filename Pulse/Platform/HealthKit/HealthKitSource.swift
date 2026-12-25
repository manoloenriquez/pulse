import Foundation
import HealthKit
import PulseCore
import PulseServices

nonisolated struct HealthKitSource: HealthDataSource {
    let store = HKHealthStore()
    let bundleID = HKSource.default().bundleIdentifier
    let types = HealthRecordType.all.filter { $0.sampleType != nil }

    private static let distances = Set(ActivityType.allCases.compactMap(\.healthDistance)).map { HKQuantityType($0) }

    /// Beyond the measurements themselves: what workouts consist of. Apple Health leaves a value out of a workout
    /// without access to its kind.
    private var readTypes: Set<HKObjectType> {
        var read = Set<HKObjectType>(types.compactMap(\.sampleType))
        read.formUnion(Self.distances)
        read.formUnion([HKSeriesType.workoutRoute()] + [.cyclingPower, .cyclingCadence, .runningPower, .swimmingStrokeCount, .flightsClimbed]
            .map { (type: HKQuantityTypeIdentifier) in HKQuantityType(type) })
        return read
    }
    private var shareTypes: Set<HKSampleType> {
        Set([.workoutType(), HKSeriesType.workoutRoute(), HKQuantityType(.activeEnergyBurned)] + Self.distances)
    }

    func requestAuthorization() async throws {
        // Writing is asked for separately, only when the user turns on saving workouts.
        try await store.requestAuthorization(toShare: [], read: readTypes)
    }

    func requestSharing() async throws { try await store.requestAuthorization(toShare: shareTypes, read: []) }

    /// Whether there is anything the user was never asked about, because this version can use more than the one before.
    /// Says nothing about the answers, which Apple Health does not tell.
    func hasMoreToAsk(sharing: Bool) async -> Bool {
        (try? await store.statusForAuthorizationRequest(toShare: sharing ? shareTypes : [], read: readTypes)) == .shouldRequest
    }

    func page(for type: HealthRecordType, since: Date, anchor: Data?, limit: Int) async throws -> HealthPage {
        guard let sampleType = type.sampleType else { throw HealthSyncError.invalidPage }
        let previous = try anchor.map { data in
            guard let value = try NSKeyedUnarchiver.unarchivedObject(ofClass: HKQueryAnchor.self, from: data)
            else { throw HealthSyncError.invalidPage }
            return value
        }
        let predicate = HKQuery.predicateForSamples(withStart: since, end: nil)
        let query = HKAnchoredObjectQueryDescriptor(predicates: [.sample(type: sampleType, predicate: predicate)],
                                                    anchor: previous, limit: limit)
        do {
            let result = try await query.result(for: store)
            var records: [HealthRecord] = []
            for sample in result.addedSamples {
                try Task.checkCancellation()
                let revision = sample.sourceRevision
                guard revision.source.bundleIdentifier != bundleID else { continue }
                let source = HealthSource(bundle: revision.source.bundleIdentifier, name: revision.source.name,
                                          product: revision.productType)
                // A kind of sleep added in a later iOS is skipped instead of blocking everything after it.
                guard let value = try await value(of: sample, for: type) else { continue }
                records.append(HealthRecord(id: sample.uuid, start: sample.startDate, end: sample.endDate, source: source,
                                            timeZoneIdentifier: sample.metadata?[HKMetadataKeyTimeZone] as? String,
                                            value: value))
            }
            let data = try NSKeyedArchiver.archivedData(withRootObject: result.newAnchor, requiringSecureCoding: true)
            return HealthPage(records: records, deleted: result.deletedObjects.map(\.uuid), anchor: data,
                              hasMore: result.addedSamples.count + result.deletedObjects.count >= limit)
        } catch HKError.errorDatabaseInaccessible { throw HealthSyncError.locked }
    }

    private func value(of sample: HKSample, for type: HealthRecordType) async throws -> HealthRecord.Value? {
        switch (type, sample) {
        case (.quantity(.mindfulMinutes), _):
            return .quantity(sample.endDate.timeIntervalSince(sample.startDate) / 60)
        case (.quantity(let kind), let sample as HKQuantitySample):
            return .quantity(sample.quantity.doubleValue(for: kind.unit.healthUnit))
        case (.sleep, let sample as HKCategorySample):
            switch HKCategoryValueSleepAnalysis(rawValue: sample.value) {
            case .inBed: return .sleep(.inBed)
            case .awake: return .sleep(.awake)
            case .asleepCore: return .sleep(.core)
            case .asleepDeep: return .sleep(.deep)
            case .asleepREM: return .sleep(.rem)
            case .asleepUnspecified: return .sleep(.asleepUnspecified)
            default: return nil
            }
        case (.heartbeatSeries, let sample as HKHeartbeatSeriesSample):
            var beats: [Heartbeat] = []
            for try await beat in HKHeartbeatSeriesQueryDescriptor(sample).results(for: store) {
                beats.append(Heartbeat(offset: beat.timeIntervalSinceStart, precededByGap: beat.precededByGap))
            }
            return .beats(beats)
        case (.workout, let workout as HKWorkout):
            return .workout(HealthWorkout(workout))
        default: throw HealthSyncError.invalidPage
        }
    }

    func hourlySums(for kind: QuantityKind, in interval: DateInterval) async throws -> [Date: Double] {
        guard let type = HealthRecordType.quantity(kind).sampleType as? HKQuantityType
        else { throw HealthSyncError.invalidPage }
        let predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            HKQuery.predicateForSamples(withStart: interval.start, end: interval.end),
            NSCompoundPredicate(notPredicateWithSubpredicate: HKQuery.predicateForObjects(from: HKSource.default())),
        ])
        // Split a fractional final hour at the actual local day boundary. A predicate alone
        // would still include the rest of a sample straddling midnight.
        let remainder = interval.duration.truncatingRemainder(dividingBy: 3600)
        let end = interval.end.addingTimeInterval(-remainder)
        var sums: [Date: Double] = [:]
        for (start, stop, seconds) in [(interval.start, end, 3600), (end, interval.end, Int(remainder))] where start < stop {
            guard seconds > 0 else { break }
            let query = HKStatisticsCollectionQueryDescriptor(
                predicate: .quantitySample(type: type, predicate: predicate), options: .cumulativeSum,
                anchorDate: start, intervalComponents: DateComponents(second: seconds))
            do {
                let collection = try await query.result(for: store)
                for stat in collection.statistics() where stat.startDate >= start && stat.startDate < stop {
                    sums[stat.startDate] = stat.sumQuantity()?.doubleValue(for: kind.unit.healthUnit)
                }
            } catch HKError.errorNoData {
                continue
            } catch HKError.errorDatabaseInaccessible { throw HealthSyncError.locked }
        }
        return sums
    }
}

nonisolated extension HealthRecordType {
    var sampleType: HKSampleType? {
        switch self {
        case .workout: return .workoutType()
        case .sleep: return HKCategoryType(.sleepAnalysis)
        case .heartbeatSeries: return HKSeriesType.heartbeat()
        case .quantity(let kind):
            switch kind {
            case .heartRate: return HKQuantityType(.heartRate)
            case .restingHeartRate: return HKQuantityType(.restingHeartRate)
            case .hrvRMSSD:
                if #available(iOS 27, *) { return HKQuantityType(.heartRateVariabilityRMSSD) }
                return nil
            case .hrvSDNN: return HKQuantityType(.heartRateVariabilitySDNN)
            case .respiratoryRate: return HKQuantityType(.respiratoryRate)
            case .oxygenSaturation: return HKQuantityType(.oxygenSaturation)
            case .wristTemperature: return HKQuantityType(.appleSleepingWristTemperature)
            case .steps: return HKQuantityType(.stepCount)
            case .activeEnergy: return HKQuantityType(.activeEnergyBurned)
            case .basalEnergy: return HKQuantityType(.basalEnergyBurned)
            case .distanceWalkingRunning: return HKQuantityType(.distanceWalkingRunning)
            case .exerciseMinutes: return HKQuantityType(.appleExerciseTime)
            case .bodyMass: return HKQuantityType(.bodyMass)
            case .height: return HKQuantityType(.height)
            case .vo2Max: return HKQuantityType(.vo2Max)
            case .mindfulMinutes: return HKCategoryType(.mindfulSession)
            }
        }
    }
}

nonisolated extension CanonicalUnit {
    var healthUnit: HKUnit {
        switch self {
        case .beatsPerMinute, .breathsPerMinute: .count().unitDivided(by: .minute())
        case .milliseconds: .secondUnit(with: .milli)
        case .fraction: .percent()
        case .degreesCelsius: .degreeCelsius()
        case .count: .count()
        case .kilocalories: .kilocalorie()
        case .meters: .meter()
        case .minutes: .minute()
        case .kilograms: .gramUnit(with: .kilo)
        case .millilitersPerKilogramMinute:
            .literUnit(with: .milli).unitDivided(by: .gramUnit(with: .kilo)).unitDivided(by: .minute())
        }
    }
}
