import CoreBluetooth
import Foundation

/// The part of the Bluetooth provider that talks to hardware, so that tests can replace it.
///
/// Not `Sendable`: an instance belongs to one provider and is only touched on that provider's queue.
protocol BluetoothCentral: AnyObject {
    /// Carries out a command. Timer commands are handled by the provider and never arrive here.
    func perform(_ command: ConnectionCommand)
}

/// Owns `CBCentralManager` and its peripherals, and translates callbacks into `CentralEvent` values.
///
/// **Isolation.** This class has mutable state and is deliberately not `Sendable`, so the compiler keeps it
/// inside the actor that created it. The only other way in is CoreBluetooth's callbacks, and those run on
/// `queue`, which is that actor's executor. No CoreBluetooth object ever leaves this class: events carry
/// identifiers and bytes only.
final class CoreBluetoothCentral: NSObject, BluetoothCentral {
    private let heartRateService = CBUUID(string: "180D")
    private let batteryService = CBUUID(string: "180F")
    private let informationService = CBUUID(string: "180A")
    private let heartRateMeasurement = CBUUID(string: "2A37")
    private let batteryLevel = CBUUID(string: "2A19")
    /// The serial number (2A25) is never read.
    private let informationFields: [CBUUID: DeviceInformationField] = [
        CBUUID(string: "2A29"): .manufacturer, CBUUID(string: "2A24"): .model,
        CBUUID(string: "2A26"): .firmwareRevision, CBUUID(string: "2A27"): .hardwareRevision,
    ]

    private let send: (CentralEvent) -> Void
    private var manager: CBCentralManager?
    /// CoreBluetooth does not keep peripherals alive, and drops the connection of one that is released.
    private var peripherals: [UUID: CBPeripheral] = [:]
    /// Peripherals whose notifications are being turned off in order to turn them on again.
    private var resubscribing: Set<UUID> = []

    /// Creating the manager is what makes iOS ask for Bluetooth permission.
    init(queue: DispatchQueue, restorationIdentifier: String?, send: @escaping (CentralEvent) -> Void) {
        self.send = send
        super.init()
        var options: [String: Any] = [CBCentralManagerOptionShowPowerAlertKey: false]
        #if os(iOS)
        if let restorationIdentifier { options[CBCentralManagerOptionRestoreIdentifierKey] = restorationIdentifier }
        #endif
        manager = CBCentralManager(delegate: self, queue: queue, options: options)
    }

    static var authorization: BluetoothAuthorization {
        switch CBCentralManager.authorization {
        case .notDetermined: .notDetermined
        case .restricted: .restricted
        case .denied: .denied
        case .allowedAlways: .allowed
        @unknown default: .denied
        }
    }

    func perform(_ command: ConnectionCommand) {
        guard let manager else { return }
        switch command {
        case .startScan:
            // Connected sensors stop advertising, so a scan alone would miss one that another app is using.
            for peripheral in manager.retrieveConnectedPeripherals(withServices: [heartRateService]) {
                send(.discovered(id: peripheral.identifier, name: peripheral.name, signalStrength: nil,
                                 isConnectedToPhone: true))
            }
            manager.scanForPeripherals(withServices: [heartRateService])
        case .stopScan:
            manager.stopScan()
        case .connect(let id):
            guard let peripheral = peripheral(id, in: manager) else {
                send(.link(.deviceNotFound(id)))
                return
            }
            manager.connect(peripheral)
        case .cancelConnection(let id):
            guard let peripheral = peripheral(id, in: manager) else { return }
            resubscribing.remove(id)
            manager.cancelPeripheralConnection(peripheral)
        case .discoverServices(let id):
            guard let peripheral = peripherals[id] else { return }
            peripheral.discoverServices([heartRateService, batteryService, informationService])
        case .subscribe(let id):
            guard let peripheral = peripherals[id],
                  let characteristic = characteristic(heartRateMeasurement, of: heartRateService, on: peripheral)
            else {
                send(.link(.subscriptionFailed(id)))
                return
            }
            if characteristic.isNotifying {
                // Restored with the subscription intact. iOS may not call back for a request that changes nothing.
                send(.link(.subscribed(id)))
            } else {
                peripheral.setNotifyValue(true, for: characteristic)
            }
        case .resubscribe(let id):
            guard let peripheral = peripherals[id],
                  let characteristic = characteristic(heartRateMeasurement, of: heartRateService, on: peripheral)
            else { return }
            if characteristic.isNotifying {
                resubscribing.insert(id)
                peripheral.setNotifyValue(false, for: characteristic)
            } else {
                peripheral.setNotifyValue(true, for: characteristic)
            }
        case .readDetails(let id):
            guard let peripheral = peripherals[id] else { return }
            for service in peripheral.services ?? [] where service.uuid != heartRateService {
                let wanted = service.uuid == batteryService ? [batteryLevel] : Array(informationFields.keys)
                peripheral.discoverCharacteristics(wanted, for: service)
            }
        case .wake, .cancelWake:
            break
        }
    }

    private func peripheral(_ id: UUID, in manager: CBCentralManager) -> CBPeripheral? {
        if let peripheral = peripherals[id] { return peripheral }
        let peripheral = manager.retrievePeripherals(withIdentifiers: [id]).first
            ?? manager.retrieveConnectedPeripherals(withServices: [heartRateService]).first { $0.identifier == id }
        if let peripheral { keep(peripheral) }
        return peripheral
    }

    private func keep(_ peripheral: CBPeripheral) {
        peripheral.delegate = self
        peripherals[peripheral.identifier] = peripheral
    }

    private func characteristic(_ uuid: CBUUID, of service: CBUUID, on peripheral: CBPeripheral) -> CBCharacteristic? {
        peripheral.services?.first { $0.uuid == service }?.characteristics?.first { $0.uuid == uuid }
    }
}

extension CoreBluetoothCentral: CBCentralManagerDelegate {
    func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        let restored = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] ?? []
        for peripheral in restored {
            keep(peripheral)
            send(.link(.restored(peripheral.identifier, isConnected: peripheral.state == .connected)))
        }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        send(.link(.authorizationChanged(Self.authorization)))
        let power: BluetoothPower = switch central.state {
        case .poweredOn: .on
        case .poweredOff: .off
        case .resetting: .resetting
        case .unsupported: .unsupported
        case .unauthorized, .unknown: .unknown
        @unknown default: .unknown
        }
        // Switching Bluetooth off invalidates every peripheral. They are retrieved again when needed.
        if power != .on, power != .unknown {
            peripherals = [:]
            resubscribing = []
        }
        // iOS also restores a scan that was running when the app ended. Nobody is waiting for it now.
        if power == .on { central.stopScan() }
        send(.link(.powerChanged(power)))
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let advertisedName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        // 127 means that the signal strength could not be read.
        let strength = RSSI.intValue == 127 ? nil : RSSI.intValue
        send(.discovered(id: peripheral.identifier, name: advertisedName ?? peripheral.name,
                         signalStrength: strength, isConnectedToPhone: false))
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        keep(peripheral)
        if let name = peripheral.name { send(.name(peripheral.identifier, name)) }
        send(.link(.connected(peripheral.identifier)))
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: (any Error)?) {
        let isPairingProblem = switch (error as? CBError)?.code {
        case .peerRemovedPairingInformation, .encryptionTimedOut: true
        default: false
        }
        send(.link(.connectionFailed(peripheral.identifier, isPairingProblem ? .pairingRejected : .generic)))
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral,
                        error: (any Error)?) {
        resubscribing.remove(peripheral.identifier)
        send(.link(.disconnected(peripheral.identifier)))
    }
}

extension CoreBluetoothCentral: CBPeripheralDelegate {
    func peripheralDidUpdateName(_ peripheral: CBPeripheral) {
        if let name = peripheral.name { send(.name(peripheral.identifier, name)) }
    }

    func peripheral(_ peripheral: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {
        guard invalidatedServices.contains(where: { $0.uuid == heartRateService }) else { return }
        send(.link(.servicesInvalidated(peripheral.identifier)))
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: (any Error)?) {
        guard error == nil else {
            send(.link(.serviceDiscoveryFailed(peripheral.identifier)))
            return
        }
        guard let service = peripheral.services?.first(where: { $0.uuid == heartRateService }) else {
            send(.link(.servicesDiscovered(peripheral.identifier, hasHeartRate: false)))
            return
        }
        // Battery and device information wait until heart rate is running: see `readDetails`.
        peripheral.discoverCharacteristics([heartRateMeasurement], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService,
                    error: (any Error)?) {
        let id = peripheral.identifier
        if service.uuid == heartRateService {
            guard error == nil else {
                send(.link(.serviceDiscoveryFailed(id)))
                return
            }
            let hasHeartRate = service.characteristics?.contains { $0.uuid == heartRateMeasurement } ?? false
            send(.link(.servicesDiscovered(id, hasHeartRate: hasHeartRate)))
            return
        }
        for characteristic in service.characteristics ?? [] {
            if characteristic.properties.contains(.read) { peripheral.readValue(for: characteristic) }
            if characteristic.uuid == batteryLevel, characteristic.properties.contains(.notify) {
                peripheral.setNotifyValue(true, for: characteristic)
            }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic,
                    error: (any Error)?) {
        guard characteristic.uuid == heartRateMeasurement else { return }
        let id = peripheral.identifier
        if error == nil, characteristic.isNotifying {
            send(.link(.subscribed(id)))
        } else if resubscribing.remove(id) != nil {
            peripheral.setNotifyValue(true, for: characteristic)
        } else {
            send(.link(.subscriptionFailed(id)))
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic,
                    error: (any Error)?) {
        guard error == nil, let value = characteristic.value else { return }
        let id = peripheral.identifier
        if characteristic.uuid == heartRateMeasurement {
            send(.heartRate(id, value))
        } else if characteristic.uuid == batteryLevel {
            send(.battery(id, value))
        } else if let field = informationFields[characteristic.uuid] {
            send(.information(id, field, value))
        }
    }
}
