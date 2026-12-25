import PulseCore
import PulseServices
import SwiftUI

// What differs between sports: which values they have, how they are written, and how they are typed in.

extension RateStyle {
    var title: String { self == .speed ? "Speed" : "Pace" }
    var averageTitle: String { "Average \(title.lowercased())" }
}

extension MetricFormatter {
    /// How fast, the way people of that sport say it. A pace where the sport has no preference.
    func rate(secondsPerMeter: Double, for activity: ActivityType) -> Output {
        switch activity.profile.rate {
        case .speed: speed(secondsPerMeter > 0 ? 1 / secondsPerMeter : 0)
        case .per100: .init(value: Self.clock((secondsPerMeter * (units == .metric ? 100 : 91.44)).rounded()), unit: units == .metric ? "/100 m" : "/100 yd")
        case .per500: .init(value: Self.clock((secondsPerMeter * 500).rounded()), unit: "/500 m")
        case .pace, nil: pace(secondsPerMeter: secondsPerMeter)
        }
    }

    func speed(_ metersPerSecond: Double) -> Output {
        units == .metric ? .init(value: number(metersPerSecond * 3.6, 1), unit: "km/h") : .init(value: number(metersPerSecond * 3600 / 1609.344, 1), unit: "mph")
    }

    func format(_ value: Double, for metric: WorkoutMetric) -> Output {
        switch metric.unit {
        case .count: .init(value: number(value), unit: "")
        case .stepsPerMinute: .init(value: number(value), unit: "steps/min")
        case .revolutionsPerMinute: .init(value: number(value), unit: "rpm")
        case .strokesPerMinute: .init(value: number(value), unit: "strokes/min")
        case .watts: .init(value: number(value), unit: "W")
        case .metersPerSecond: speed(value)
        case .elevation: elevation(value)
        case .poolMeters: .init(value: (value / entry(metric).scale).formatted(.number.precision(.fractionLength(0...1))), unit: entry(metric).unit)
        case .seconds: .init(value: Self.clock(value), unit: "")
        }
    }

    /// How a value is typed in: the unit beside the field, and what one of it is in the stored unit.
    func entry(_ metric: WorkoutMetric) -> (unit: String, scale: Double) {
        switch metric.unit {
        case .metersPerSecond: units == .metric ? ("km/h", 1 / 3.6) : ("mph", 1609.344 / 3600)
        case .elevation: units == .metric ? ("m", 1) : ("ft", 0.3048)
        case .poolMeters: units == .metric ? ("m", 1) : ("yd", 0.9144)
        default: (format(1, for: metric).unit, 1)
        }
    }
}

extension ActivityType {
    nonisolated var hasDistance: Bool { profile.hasDistance }

    /// Every activity under its group, in the order they are listed.
    static let groups: [(group: ActivityGroup, activities: [ActivityType])] = ActivityGroup.allCases.map { group in
        (group, allCases.filter { $0.profile.group == group })
    }

    /// Shown first until someone has favourites of their own.
    static let popular: [ActivityType] = [.strength, .outdoorRun, .walk, .cycling, .hiit, .yoga]

    /// What people also call it, so that searching finds it.
    var searchWords: String {
        switch self {
        case .downhillSkiing: "ski alpine downhill snow"
        case .snowboarding: "snow board"
        case .crossCountrySkiing: "nordic langlauf ski"
        case .indoorRun: "treadmill running"
        case .outdoorRun, .trailRun: "running jogging"
        case .walk: "walking"
        case .hiking: "hiking trekking"
        case .cycling: "bike biking ride road"
        case .indoorCycling: "bike spin spinning trainer"
        case .mountainBiking: "bike mtb ride"
        case .strength: "weights lifting gym"
        case .crossTraining: "functional crossfit hyrox wod circuit"
        case .hiit: "interval circuit tabata"
        case .rowing: "erg rower machine"
        case .elliptical: "cross trainer"
        case .stairClimbing: "stairmaster stairs stepper"
        case .jumpRope: "skipping"
        case .skating: "ice inline roller"
        case .swimming, .openWaterSwimming: "swimming pool lake sea"
        case .paddling: "kayaking canoeing"
        case .paddleboarding: "sup stand up"
        case .surfing: "surf waves"
        case .soccer: "football futsal"
        case .climbing: "bouldering"
        case .boxing: "kickboxing"
        case .martialArts: "judo karate bjj mma muay thai"
        case .mobility: "stretching flexibility"
        case .dance: "zumba dancing"
        default: ""
        }
    }

    func matches(_ search: String) -> Bool {
        let words = search.split(separator: " ")
        return words.allSatisfy { title.localizedStandardContains($0) || searchWords.localizedStandardContains($0) }
    }
}

/// The values that belong to this sport, as far as they are known.
struct SportMetrics: View {
    let workout: Workout
    var style: Font.TextStyle = .title2
    @Environment(\.metricFormatter) private var formatter

    var body: some View {
        ForEach(workout.activity.profile.metrics.filter { workout[$0] != nil }) { metric in
            if let value = workout[metric] { LabeledMetric(metric.title, formatter.format(value, for: metric), style: style) }
        }
    }
}

/// Fields for what only the person who was there knows, such as the score or the length of the pool.
struct SportFields: View {
    @Binding var workout: Workout
    /// Values that were measured, and are shown elsewhere.
    var except: Set<WorkoutMetric> = []
    @Environment(\.metricFormatter) private var formatter

    static func metrics(for workout: Workout, except: Set<WorkoutMetric>) -> [WorkoutMetric] {
        workout.activity.profile.metrics.filter { !$0.isMeasured && !except.contains($0) }
    }

    var body: some View {
        let metrics = Self.metrics(for: workout, except: except)
        ForEach(metrics) { metric in
            let (unit, scale) = formatter.entry(metric)
            HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
                Text(metric.title).font(.body).foregroundStyle(Palette.textPrimary).accessibilityHidden(true)
                Spacer(minLength: Space.m)
                NumberField(title: metric.title, value: workout[metric].map { $0 / scale }, maximumFractionDigits: metric.unit == .poolMeters ? 1 : 0,
                            font: .metric(.body), alignment: .trailing) {
                    workout[metric] = $0 > 0 || metric.allowsZero ? $0 * scale : nil
                }
                .frame(maxWidth: 110, minHeight: 44).accessibilityIdentifier("metric.\(metric.rawValue)")
                if !unit.isEmpty { Text(unit).font(.footnote.weight(.medium)).foregroundStyle(Palette.textSecondary) }
            }
            .frame(minHeight: 52)
            if metric != metrics.last { RowDivider() }
        }
    }
}

nonisolated extension Workout {
    /// Lengths of a known pool are a distance.
    mutating func measurePool() {
        guard activity == .swimming, distanceMeters == nil, let lengths = self[.lengths], let pool = self[.poolLength] else { return }
        distanceMeters = lengths * pool
    }
}

/// The runs of a day on the slopes, one line each.
struct RunTable: View {
    let runs: [SnowAnalysis.Run]
    var timeZone = TimeZone.current
    @Environment(\.metricFormatter) private var formatter
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let deepest = runs.map(\.descent).max() ?? 1
        VStack(spacing: Space.s) {
            ForEach(runs) { run in
                let descent = formatter.elevation(run.descent), speed = run.maximumSpeed.map(formatter.speed)
                HStack(spacing: Space.m) {
                    Text("\(run.index)").font(.subheadline.monospacedDigit()).foregroundStyle(Palette.textSecondary).frame(minWidth: 24, alignment: .leading)
                    Text(descent.joined).font(.metric(.subheadline)).foregroundStyle(Palette.textPrimary).frame(minWidth: 64, alignment: .leading)
                    if typeSize.isAccessibilitySize { Spacer(minLength: 0) } else {
                        GeometryReader { proxy in
                            Capsule().fill(Palette.strain.opacity(0.45)).frame(width: max(6, proxy.size.width * run.descent / max(deepest, 1)), height: 10).frame(maxHeight: .infinity)
                        }
                        .frame(height: 20)
                        Text(formatter.distance(run.distance).joined).font(.subheadline.monospacedDigit()).foregroundStyle(Palette.textSecondary)
                    }
                    if let speed { Text(speed.joined).font(.subheadline.monospacedDigit()).foregroundStyle(Palette.textSecondary).frame(minWidth: 82, alignment: .trailing) }
                }
                .lineLimit(1).frame(minHeight: 28)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Run \(run.index), \(run.start.formatted(time))")
                .accessibilityValue(["\(descent.joined) down", formatter.distance(run.distance).joined, speed.map { "top speed \($0.joined)" }].compactMap(\.self).joined(separator: ", "))
            }
        }
    }

    private var time: Date.FormatStyle {
        var style = Date.FormatStyle(date: .omitted, time: .shortened)
        style.timeZone = timeZone
        return style
    }
}
