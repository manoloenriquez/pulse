import Foundation
import PulseCore

public struct TroubleshootingStep: Hashable, Sendable, Identifiable {
    public enum Action: String, Hashable, Sendable {
        /// Open this app's page in Settings.
        case openSettings
        /// Try to connect to the same sensor again.
        case reconnect
        case scan
    }

    public let id: String
    public var title: String
    public var detail: String
    /// Something Pulse can do for the user. Nil when only the user can do it.
    public var action: Action?
}

public enum Troubleshooter {
    /// Steps in the order to try them, most likely first. Empty when nothing is wrong.
    public static func advice(for snapshot: WearableSnapshot) -> [TroubleshootingStep] {
        let isWhoop = snapshot.device.map {
            $0.kind == .whoop || DeviceRecognizer.kind(name: $0.name, manufacturer: $0.manufacturer) == .whoop
        } ?? false

        switch snapshot.connection {
        case .bluetoothUnavailable: return [bluetoothRestarting]
        case .bluetoothOff: return [turnOnBluetooth]
        case .waitingForAuthorization: return [allowPrompt]
        case .unauthorized: return [allowInSettings]
        case .scanning, .idle:
            return [wearSensor, startBroadcast, moveCloser]
        case .connecting, .discoveringServices, .subscribing, .connected:
            return []
        case .userDisconnected:
            return [step("reconnect", "Connect again", "You disconnected this sensor. Pulse will not reconnect until you ask.", .reconnect)]
        case .unsupported:
            return isWhoop ? [closeWhoopApp, whoopBroadcast, reconnect] : [notAHeartRateSensor, startBroadcast, scanAgain]
        case .disconnected(.deviceNotFound):
            return [step("addAgain", "Add the sensor again", "iOS no longer recognizes it, which can happen after restoring an iPhone. Your recordings are safe.", .scan)]
        case .disconnected(.pairingRejected):
            return [
                step("forgetInSettings", "Remove it in Settings",
                     "Open Settings, then Bluetooth, tap the info button next to the sensor and choose Forget This Device."),
                reconnect,
            ]
        case .recovering:
            return isWhoop ? [moveCloser, wearSensor, closeWhoopApp, whoopBroadcast]
                : [moveCloser, wearSensor, otherConnections, replaceBattery]
        case .connectedWithoutMeasurements:
            return isWhoop ? [wearSensor, closeWhoopApp, whoopBroadcast, reconnect, whoopStorage]
                : [wearSensor, startBroadcast, otherConnections, reconnect]
        case .receiving:
            if snapshot.contact == .notDetected { return [improveContact] }
            if let device = snapshot.device, device.capabilities.contains(.liveHeartRate),
               !device.capabilities.contains(.heartbeatIntervals) {
                return [noIntervals]
            }
            return []
        }
    }

    // MARK: - Steps

    private static func step(_ id: String, _ title: String, _ detail: String,
                             _ action: TroubleshootingStep.Action? = nil) -> TroubleshootingStep {
        TroubleshootingStep(id: id, title: title, detail: detail, action: action)
    }

    private static let bluetoothRestarting = step(
        "bluetoothUnavailable", "Wait a moment",
        "Bluetooth is restarting or not available on this device. Pulse continues when it is back.")
    private static let turnOnBluetooth = step(
        "turnOnBluetooth", "Turn on Bluetooth",
        "Use Settings or Control Center. Pulse reconnects by itself.")
    private static let allowPrompt = step(
        "allowPrompt", "Allow Bluetooth", "Pulse needs it to reach your heart rate sensor.")
    private static let allowInSettings = step(
        "allowInSettings", "Allow Bluetooth for Pulse", "Bluetooth access is off. You can turn it on in Settings.", .openSettings)
    private static let wearSensor = step(
        "wearSensor", "Put the sensor on",
        "Wear it snugly and make sure it is charged. Many sensors send nothing until they are worn.")
    private static let improveContact = step(
        "improveContact", "Adjust the sensor",
        "It reports no skin contact. Move it slightly or tighten it. For a chest strap, moisten the electrodes.")
    private static let moveCloser = step(
        "moveCloser", "Bring your iPhone closer", "Within a few meters, without your body between the two.")
    private static let startBroadcast = step(
        "startBroadcast", "Turn on heart rate broadcast",
        "Watches usually need this setting. Chest straps send as soon as they are worn.")
    private static let otherConnections = step(
        "otherConnections", "Close other apps that use the sensor",
        "Some sensors allow only one connection. Check other phones, watches and gym equipment too.")
    private static let replaceBattery = step(
        "replaceBattery", "Check the sensor's battery", "Charge it, or replace its coin cell.")
    private static let reconnect = step(
        "reconnect", "Reconnect", "Start a fresh connection from Pulse.", .reconnect)
    private static let scanAgain = step(
        "scanAgain", "Search again", "Look for another heart rate sensor nearby.", .scan)
    private static let notAHeartRateSensor = step(
        "notAHeartRateSensor", "Check that this is a heart rate sensor",
        "It connected, but does not offer the standard Bluetooth heart rate service.")
    private static let noIntervals = step(
        "noIntervals", "Heart rate only",
        "This sensor has not sent heartbeat intervals. Heart rate variability needs a sensor that does.")

    private static let closeWhoopApp = step(
        "closeWhoopApp", "Close the WHOOP app",
        "If it is installed, it may be holding the connection. Close it, then try again.")
    private static let whoopBroadcast = step(
        "whoopBroadcast", "Check heart rate broadcast in the WHOOP app",
        "If your app offers this setting for the band, turn it on.")
    private static let whoopStorage = step(
        "whoopStorage", "What to expect from WHOOP",
        "WHOOP may restrict access to data stored on the band. Pulse uses only the live heart rate it broadcasts. If the band broadcasts nothing, Pulse cannot record from it.")
}
