import PulseCore
import SwiftUI

/// How a metric is named, coloured, formatted and explained, in one place.
struct MetricPresentation {
    let title: String
    let symbol: String
    let color: Color
    /// Whether a higher value is generally favourable. `nil` when neither direction is better.
    let higherIsBetter: Bool?
    let summary: String
    let method: String
}

extension MetricID {
    var presentation: MetricPresentation {
        switch self {
        case .recovery:
            .init(title: "Recovery", symbol: "arrow.trianglehead.2.clockwise", color: Palette.recovery, higherIsBetter: true,
                  summary: "How ready your body looks for effort today, compared with your own normal.",
                  method: "Combines overnight HRV, resting heart rate, sleep and recent strain, each measured against your last 60 days. A day exactly at your normal scores 63.")
        case .strain:
            .init(title: "Strain", symbol: "bolt", color: Palette.strain, higherIsBetter: nil,
                  summary: "The cardiovascular load you have built up today.",
                  method: "Adds up time above 30% of your heart rate reserve, weighting harder minutes more (Banister training impulse), then maps the total to 0–100. It does not capture muscular load.")
        case .sleep:
            .init(title: "Sleep", symbol: "moon", color: Palette.sleep, higherIsBetter: true,
                  summary: "How well last night covered the sleep you need.",
                  method: "70% sleep against your need, 15% regular timing and 15% efficiency. Parts without data are left out rather than counted against you.")
        case .energy:
            .init(title: "Energy", symbol: "battery.75percent", color: Palette.energy, higherIsBetter: true,
                  summary: "A rough estimate of what you have left in reserve.",
                  method: "Starts from recovery and sleep, drains with time awake and strain, and refills with naps. Shown to the nearest 5 because the inputs do not support more.")
        case .stress:
            .init(title: "Stress", symbol: "waveform.path.ecg", color: Palette.caution, higherIsBetter: false,
                  summary: "How activated your body was while you were not exercising.",
                  method: "Compares still, awake periods with your resting heart rate and HRV. It reflects physical arousal of any cause, including caffeine, heat or excitement, not emotion.")
        case .heartRate:
            .init(title: "Heart rate", symbol: "heart", color: Palette.heart, higherIsBetter: nil,
                  summary: "Beats per minute from your best available source.",
                  method: "Readings are kept as recorded. When two devices overlap, Pulse uses the higher-priority one and never averages them.")
        case .restingHeartRate:
            .init(title: "Resting heart rate", symbol: "heart.circle", color: Palette.heart, higherIsBetter: false,
                  summary: "Your heart rate at full rest.",
                  method: "Uses the value your device reports. Without one, Pulse takes the lowest 30-minute average during your main sleep.")
        case .hrvRMSSD:
            .init(title: "HRV (RMSSD)", symbol: "waveform.path", color: Palette.recovery, higherIsBetter: true,
                  summary: "Beat-to-beat variation, dominated by the parasympathetic nervous system.",
                  method: "The median of clean 5-minute windows of true heartbeat intervals during sleep. It is never estimated from heart rate, and it cannot be compared with SDNN.")
        case .hrvSDNN:
            .init(title: "HRV (SDNN)", symbol: "waveform.path", color: Palette.recovery, higherIsBetter: true,
                  summary: "Overall variation between heartbeats, as Apple Watch reports it.",
                  method: "Imported from Apple Health or calculated from heartbeat intervals. SDNN and RMSSD are different measurements and are kept apart.")
        case .hrvMorning:
            .init(title: "Morning HRV", symbol: "sunrise", color: Palette.recovery, higherIsBetter: true,
                  summary: "RMSSD from a short, still session after waking.",
                  method: "Measured from true heartbeat intervals over one to five minutes. Kept apart from overnight HRV because the two are not comparable.")
        case .napMinutes:
            .init(title: "Naps", symbol: "sun.haze", color: Palette.sleep, higherIsBetter: nil,
                  summary: "Daytime sleep.", method: "Reduces sleep debt and refills energy. It does not change last night's score.")
        case .respiratoryRate:
            .init(title: "Respiratory rate", symbol: "lungs", color: Palette.sleep, higherIsBetter: nil,
                  summary: "Breaths per minute while asleep.", method: "Imported from Apple Health.")
        case .oxygenSaturation:
            .init(title: "Blood oxygen", symbol: "drop", color: Palette.strain, higherIsBetter: true,
                  summary: "Oxygen saturation of your blood.", method: "Imported from Apple Health.")
        case .wristTemperature:
            .init(title: "Wrist temperature", symbol: "thermometer.medium", color: Palette.energy, higherIsBetter: nil,
                  summary: "Skin temperature at the wrist during sleep.", method: "Imported from Apple Health.")
        case .steps:
            .init(title: "Steps", symbol: "shoeprints.fill", color: Palette.energy, higherIsBetter: true,
                  summary: "Steps across your devices.",
                  method: "Apple Health's merged total, which already removes overlap between iPhone, watch and other devices.")
        case .activeEnergy:
            .init(title: "Active energy", symbol: "flame", color: Palette.energy, higherIsBetter: nil,
                  summary: "Estimated energy used above rest.", method: "Apple Health's merged total.")
        case .vo2Max:
            .init(title: "VO\u{2082} max", symbol: "wind", color: Palette.strain, higherIsBetter: true,
                  summary: "Estimated maximal oxygen uptake.", method: "Imported from Apple Health.")
        case .bodyMass:
            .init(title: "Weight", symbol: "scalemass", color: Palette.textSecondary, higherIsBetter: nil,
                  summary: "Your body weight.", method: "Imported from Apple Health or entered by you.")
        case .sleepDuration:
            .init(title: "Time asleep", symbol: "moon", color: Palette.sleep, higherIsBetter: true,
                  summary: "How long you slept in your main sleep.",
                  method: "As reported by your device, or the span you entered minus time awake. Time in bed alone does not count as sleep.")
        case .sleepDebt:
            .init(title: "Sleep debt", symbol: "moon.zzz", color: Palette.sleep, higherIsBetter: false,
                  summary: "Sleep you have missed recently, with older nights counting less.",
                  method: "Shortfall against your goal over the last 14 nights, fading 10% per day. Nights without data are skipped.")
        case .sleepEfficiency:
            .init(title: "Sleep efficiency", symbol: "bed.double", color: Palette.sleep, higherIsBetter: true,
                  summary: "Share of time in bed spent asleep.", method: "Only calculated when your device records time in bed.")
        case .sleepConsistency:
            .init(title: "Sleep consistency", symbol: "clock", color: Palette.sleep, higherIsBetter: true,
                  summary: "How regular your bedtime and wake time are.", method: "Based on how much both vary over 14 nights.")
        case .trainingLoad:
            .init(title: "Training load", symbol: "chart.bar", color: Palette.strain, higherIsBetter: nil,
                  summary: "Your rolling cardiovascular load.", method: "A 28-day weighted average of daily training impulse.")
        case .strengthVolume:
            .init(title: "Strength volume", symbol: "dumbbell", color: Palette.strain, higherIsBetter: nil,
                  summary: "Total weight moved in working sets.", method: "Repetitions times load. Kept separate from strain.")
        case .workoutMinutes:
            .init(title: "Workout time", symbol: "stopwatch", color: Palette.strain, higherIsBetter: nil,
                  summary: "Active minutes in recorded workouts.", method: "Pauses are excluded.")
        }
    }

    var title: String { presentation.title }
    var color: Color { presentation.color }
    var symbol: String { presentation.symbol }
}

/// Locale- and preference-aware formatting. Values arrive in canonical or display-neutral units.
struct MetricFormatter {
    var units: UnitSystem = .metric
    var weight: WeightUnit = .kilograms

    struct Output: Hashable {
        var value: String
        var unit: String
        var joined: String { unit.isEmpty ? value : (unit == "%" ? value + unit : "\(value) \(unit)") }
    }

    func format(_ value: Double, for metric: MetricID) -> Output {
        switch metric {
        case .recovery, .strain, .sleep, .energy, .stress: .init(value: number(value), unit: "")
        case .heartRate, .restingHeartRate: .init(value: number(value), unit: "bpm")
        case .hrvRMSSD, .hrvSDNN, .hrvMorning: .init(value: number(value), unit: "ms")
        case .respiratoryRate: .init(value: number(value, 1), unit: "br/min")
        case .oxygenSaturation: .init(value: number(value * 100), unit: "%")
        case .wristTemperature:
            units == .metric ? .init(value: number(value, 1), unit: "°C") : .init(value: number(value * 9 / 5 + 32, 1), unit: "°F")
        case .steps: .init(value: number(value), unit: "steps")
        case .activeEnergy: .init(value: number(value), unit: "kcal")
        case .vo2Max: .init(value: number(value, 1), unit: "mL/kg/min")
        case .bodyMass: mass(value, digits: 1)
        case .sleepDebt, .sleepDuration: .init(value: Self.duration(minutes: value), unit: "")
        case .sleepEfficiency: .init(value: number(value * 100), unit: "%")
        case .sleepConsistency: .init(value: number(value), unit: "%")
        case .trainingLoad: .init(value: number(value), unit: "load")
        case .strengthVolume: mass(value, digits: 0)
        case .workoutMinutes, .napMinutes: .init(value: Self.duration(minutes: value), unit: "")
        }
    }

    func number(_ value: Double, _ digits: Int = 0) -> String {
        value.formatted(.number.precision(.fractionLength(digits)))
    }

    func mass(_ kilograms: Double, digits: Int) -> Output {
        weight == .kilograms
            ? .init(value: number(kilograms, digits), unit: "kg")
            : .init(value: number(kilograms * 2.204_622_621_8, digits), unit: "lb")
    }

    /// Loads lifted: at most two decimals, trailing zeros dropped (62.5, 60).
    func load(_ kilograms: Double) -> Output {
        let value = weight == .kilograms ? kilograms : kilograms * 2.204_622_621_8
        // Rounded by hand: a rounding increment makes the formatter keep trailing zeros.
        return .init(value: ((value * 4).rounded() / 4).formatted(.number.precision(.fractionLength(0...2))),
                     unit: weight == .kilograms ? "kg" : "lb")
    }

    func distance(_ meters: Double) -> Output {
        units == .metric ? .init(value: number(meters / 1000, 2), unit: "km")
            : .init(value: number(meters / 1609.344, 2), unit: "mi")
    }

    /// Pace per kilometre or mile, `m:ss`.
    func pace(secondsPerMeter: Double) -> Output {
        let exact = (secondsPerMeter * (units == .metric ? 1000 : 1609.344)).rounded(), unit = units == .metric ? "/km" : "/mi"
        // Slower than ten hours is standing still, and a number too large for an integer must not end the app.
        guard (0..<36_000).contains(exact) else { return .init(value: "–", unit: unit) }
        let seconds = Int(exact)
        return .init(value: "\(seconds / 60):" + String(format: "%02d", seconds % 60), unit: unit)
    }

    func elevation(_ meters: Double) -> Output {
        units == .metric ? .init(value: number(meters), unit: "m") : .init(value: number(meters * 3.280_84), unit: "ft")
    }

    /// "7h 12m", "45m", "0m".
    static func duration(minutes: Double) -> String {
        let total = Int(minutes.rounded())
        let hours = total / 60, rest = abs(total % 60)
        return hours == 0 ? "\(total)m" : (rest == 0 ? "\(hours)h" : "\(hours)h \(rest)m")
    }

    /// "1:02:07" or "12:07".
    static func clock(_ seconds: TimeInterval) -> String {
        let total = seconds.isFinite ? Int(min(max(0, seconds), 1e9)) : 0
        let h = total / 3600, m = total / 60 % 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}

extension EnvironmentValues {
    @Entry var metricFormatter = MetricFormatter()
}

extension UnavailableReason {
    /// Short label for tight spaces.
    var shortText: String {
        switch self {
        case .calibrating(let have, let need): "\(have) of \(need) nights"
        case .noData: "No data"
        case .insufficientCoverage: "Too little data"
        case .missingInputs: "Missing input"
        case .profileIncomplete: "Profile needed"
        case .notYet: "Not yet"
        }
    }

    func explanation(for metric: MetricID) -> String {
        let name = metric.title.lowercased()
        return switch self {
        case .calibrating(let have, let need):
            "Pulse compares you with your own normal, which takes at least \(need) nights to learn. You have \(have) so far."
        case .noData: "Nothing was recorded for this day, so there is no \(name) to show."
        case .insufficientCoverage(let fraction):
            "Only \(Int((fraction * 100).rounded()))% of the needed data was recorded. A \(name) value from that would be misleading."
        case .missingInputs(let metrics):
            "This needs " + metrics.map { $0.title }.formatted(.list(type: .or)) + ", which no source recorded."
        case .profileIncomplete: "Add your birth date or maximum heart rate in your profile, plus a resting heart rate, to calculate \(name)."
        case .notYet: "The day is still in progress. Check back later."
        }
    }
}
