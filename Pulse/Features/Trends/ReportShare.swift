import CoreTransferable
import Foundation
import PulseCore
import PulseMetrics
import UniformTypeIdentifiers

/// What can appear in a shared report. Journal answers, names and birth dates are never offered.
nonisolated enum ShareItem: String, CaseIterable, Identifiable, Sendable {
    case sleepDuration, workouts, steps, strength, recovery, strain, hrv, restingHeartRate
    var id: String { rawValue }

    /// Heart readings and scores are left out until the user adds them.
    static let defaultSelection: Set<ShareItem> = [.sleepDuration, .workouts, .steps]

    var title: String {
        switch self {
        case .sleepDuration: "Sleep"
        case .workouts: "Workouts"
        case .steps: "Steps"
        case .strength: "Strength volume"
        case .recovery: "Recovery"
        case .strain: "Strain"
        case .hrv: "Heart rate variability"
        case .restingHeartRate: "Resting heart rate"
        }
    }

    func metric(hrv: MetricID) -> MetricID {
        switch self {
        case .sleepDuration: .sleepDuration
        case .workouts: .workoutMinutes
        case .steps: .steps
        case .strength: .strengthVolume
        case .recovery: .recovery
        case .strain: .strain
        case .hrv: hrv
        case .restingHeartRate: .restingHeartRate
        }
    }
}

/// CSV of the selected daily numbers only.
nonisolated enum ReportCSV {
    static func make(days: [LocalDay], values: [MetricID: [LocalDay: Double]], selection: Set<ShareItem>,
                     hrv: MetricID, isDemo: Bool) -> String {
        let items = ShareItem.allCases.filter(selection.contains)
        var lines: [String] = []
        if isDemo { lines.append("# Demo data") }
        lines.append((["date"] + items.map { column($0, hrv: hrv) }).joined(separator: ","))
        for day in days {
            let cells = items.map { item -> String in
                guard let value = values[item.metric(hrv: hrv)]?[day], value.isFinite else { return "" }
                return number(value)
            }
            lines.append(([day.description] + cells).joined(separator: ","))
        }
        return lines.joined(separator: "\r\n") + "\r\n"
    }

    private static func column(_ item: ShareItem, hrv: MetricID) -> String {
        switch item {
        case .sleepDuration: "sleep_minutes"
        case .workouts: "workout_minutes"
        case .steps: "steps"
        case .strength: "strength_volume_kg"
        case .recovery: "recovery_score"
        case .strain: "strain_score"
        case .hrv: "\(hrv.rawValue)_ms"
        case .restingHeartRate: "resting_heart_rate_bpm"
        }
    }

    /// Point as the decimal separator regardless of locale, so that any spreadsheet reads it.
    private static func number(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), value)
    }
}

/// Handed to the share sheet as data, so that Pulse writes no temporary files of its own.
nonisolated struct ReportImageFile: Transferable, Sendable {
    let png: Data
    let name: String

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .png) { $0.png }
            .suggestedFileName { "\($0.name).png" }
    }
}

nonisolated struct ReportCSVFile: Transferable, Sendable {
    let text: String
    let name: String

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .commaSeparatedText) { Data($0.text.utf8) }
            .suggestedFileName { "\($0.name).csv" }
    }
}
