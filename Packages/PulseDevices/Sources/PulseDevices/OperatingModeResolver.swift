import Foundation
import PulseCore

public struct OperatingModeStatus: Hashable, Sendable {
    public var mode: OperatingMode
    public var title: String
    public var explanation: String
    /// What the user can rely on now.
    public var works: [String]
    /// What is missing, and why.
    public var limitations: [String]
}

public enum OperatingModeResolver {
    /// - Parameters:
    ///   - capabilities: What the connected or remembered sensor has demonstrated. Empty without a sensor.
    ///   - hasRecentHealthKitData: Apple Health has delivered data recently enough to use.
    public static func resolve(capabilities: Set<DeviceCapability>, hasRecentHealthKitData: Bool,
                               isDemo: Bool = false) -> OperatingModeStatus {
        if isDemo {
            return OperatingModeStatus(
                mode: .demo, title: "Demo data",
                explanation: "Everything shown is simulated. Nothing here was measured from you.",
                works: ["Every screen, with sample data"],
                limitations: ["Demo data is kept apart from your own and is never written to Apple Health."])
        }

        let hasIntervals = capabilities.contains(.heartbeatIntervals)
        guard capabilities.contains(.liveHeartRate) else {
            return hasRecentHealthKitData ? healthKit : manual
        }

        var works = ["Live heart rate while the sensor is connected", "Strain and workout heart rate"]
        var limitations: [String] = []
        if hasIntervals {
            works.append("Heart rate variability and recovery from recorded heartbeat intervals")
        } else {
            limitations.append("This sensor has not sent heartbeat intervals, so it cannot provide heart rate variability.")
        }

        if capabilities.contains(.historicalRecordings), hasIntervals {
            works.append("Recordings made while your iPhone was out of range")
            return OperatingModeStatus(
                mode: .full, title: "Full",
                explanation: "Your sensor streams live and also delivers its stored recordings.",
                works: works, limitations: limitations)
        }
        limitations.append("Time out of range of your iPhone is not recorded. PULSE cannot read recordings stored on the sensor.")

        if hasRecentHealthKitData {
            works.append("Steps, sleep, workouts and other data that Apple Health shares")
            return OperatingModeStatus(
                mode: .hybrid, title: "Sensor and Apple Health",
                explanation: "Your sensor provides live heart rate. Apple Health fills in the rest.",
                works: works, limitations: limitations)
        }
        limitations.append("Steps and sleep stages need Apple Health or your own entries.")
        return OperatingModeStatus(
            mode: .live, title: "Live sensor",
            explanation: "PULSE records directly from your sensor while it is connected.",
            works: works, limitations: limitations)
    }

    private static let healthKit = OperatingModeStatus(
        mode: .healthKit, title: "Apple Health",
        explanation: "PULSE uses the data your other apps and devices save to Apple Health.",
        works: ["Trends, sleep and activity from Apple Health", "Heart rate variability, when a device saves it"],
        limitations: ["Data appears when the other app shares it, not live.",
                      "Connect a heart rate sensor for live heart rate."])

    private static let manual = OperatingModeStatus(
        mode: .manual, title: "Your own entries",
        explanation: "No sensor or Apple Health data yet. PULSE works with what you enter.",
        works: ["Journal, strength workouts and values you enter"],
        limitations: ["Recovery, strain and sleep analysis need a sensor or Apple Health."])
}
