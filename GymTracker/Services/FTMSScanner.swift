import Foundation
import CoreBluetooth
import Observation
import OSLog

private enum FTMSLog {
    static let logger = Logger(subsystem: "GymTracker", category: "FTMS")
}

struct FTMSDiscovery: Identifiable, Equatable {
    var id: UUID
    var name: String
    var rssi: Int
    var kind: FTMSMachineKind = .other
    var isVerified = false
    var verificationFailed = false
    var inspection: FTMSInspection?
    var advertisementFields: [String: String] = [:]
}

struct FTMSInspection: Equatable {
    var manufacturer: String?
    var model: String?
    var features: FTMSFeatures?
    var dataCharacteristics: [String] = []
    var hasTrainingStatus = false
    var hasMachineStatus = false
    var hasControlPoint = false
    var hasSpeedRange = false
    var hasInclinationRange = false
}

@MainActor
@Observable
final class FTMSScanner: NSObject, @preconcurrency CBCentralManagerDelegate,
                          @preconcurrency CBPeripheralDelegate {
    private(set) var machines: [FTMSDiscovery] = []
    private(set) var status = "Tap Scan to look for nearby FTMS machines."
    private(set) var isScanning = false
    private(set) var verifyingID: UUID?
    private(set) var capturingID: UUID?
    private(set) var captureCount = 0
    private(set) var captureSaveErrorCode: Int?
    private(set) var captureSaveErrorDomain: String?
    private(set) var recentCapture: [FTMSCaptureRecord] = []
    private(set) var liveFeed = FTMSLiveFeed()

    @ObservationIgnored private var central: CBCentralManager?
    @ObservationIgnored private var peripherals: [UUID: CBPeripheral] = [:]
    @ObservationIgnored private var wantsScan = false
    @ObservationIgnored private var verificationTimeout: Task<Void, Never>?
    @ObservationIgnored private let serviceUUID = CBUUID(string: "1826")
    @ObservationIgnored private let deviceInformationUUID = CBUUID(string: "180A")
    @ObservationIgnored private var pendingServices: Set<String> = []
    @ObservationIgnored private var pendingReads: Set<String> = []
    @ObservationIgnored private var inspection = FTMSInspection()
    @ObservationIgnored private var captureRequested = false
    @ObservationIgnored private var sessionValueCount = 0
    @ObservationIgnored private var captureCharacteristics: [CBCharacteristic] = []
    @ObservationIgnored private var captureDiscoveryErrors: [String] = []
    @ObservationIgnored private let captureStore = FTMSCaptureStore(url: FTMSCaptureStore.defaultURL)

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: nil)
    }

    func start() {
        guard verifyingID == nil, capturingID == nil else { return }
        wantsScan = true
        machines = []
        guard let central else { return }
        guard central.state == .poweredOn else {
            status = "Bluetooth is unavailable. Turn it on and allow GymTracker access."
            FTMSLog.logger.info("scan_waiting bluetooth_state=\(central.state.rawValue)")
            return
        }
        central.scanForPeripherals(withServices: [serviceUUID], options: nil)
        isScanning = true
        status = "Scanning for FTMS advertisements…"
        FTMSLog.logger.info("scan_started")
    }

    func stop() {
        wantsScan = false
        stopCapture()
        captureRequested = false
        captureCharacteristics = []
        captureDiscoveryErrors = []
        finishVerification()
        central?.stopScan()
        isScanning = false
        for peripheral in peripherals.values where peripheral.state != .disconnected {
            central?.cancelPeripheralConnection(peripheral)
        }
        FTMSLog.logger.info("scan_stopped")
    }

    func verify(_ id: UUID) {
        guard let peripheral = peripherals[id], let central else { return }
        guard verifyingID == nil, capturingID == nil else { return }
        guard central.state == .poweredOn else {
            status = "Bluetooth is unavailable."
            return
        }
        for other in peripherals.values where other.identifier != id && other.state == .connected {
            central.cancelPeripheralConnection(other)
            FTMSLog.logger.info("previous_machine_connection_released")
        }
        verifyingID = id
        pendingServices = []
        pendingReads = []
        inspection = FTMSInspection()
        captureCharacteristics = []
        captureDiscoveryErrors = []
        if let index = machines.firstIndex(where: { $0.id == id }) {
            machines[index].verificationFailed = false
            machines[index].inspection = nil
        }
        let isConnected = peripheral.state == .connected
        status = isConnected ? "Using the existing Bluetooth connection to inspect the machine…"
                             : "Connecting to verify the selected machine…"
        peripheral.delegate = self
        if captureRequested {
            guard recordCapture(id: id, event: isConnected ? "connection_reused" : "connect_requested",
                                detail: "Bluetooth state: \(central.state.rawValue); peripheral state: \(peripheral.state.rawValue)") else {
                verifyingID = nil
                return
            }
        }
        if isConnected {
            beginServiceDiscovery(peripheral)
            FTMSLog.logger.info("verification_reused_connection")
        } else {
            central.connect(peripheral, options: nil)
            FTMSLog.logger.info("verification_started")
        }
        verificationTimeout = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 25_000_000_000) }
            catch { return }
            guard let self, self.verifyingID == id else { return }
            self.failVerification(peripheral, reason: "verification_timed_out")
            self.central?.cancelPeripheralConnection(peripheral)
        }
    }

    @discardableResult
    func capture(_ id: UUID) -> String {
        let plan = FTMSCapturePlan.decide(machineID: id, verifyingID: verifyingID,
                                          capturingID: capturingID,
                                          isConnected: peripherals[id]?.state == .connected)
        switch plan {
        case .alreadyCapturing:
            status = "Already capturing this machine. Live values are shown below."
            FTMSLog.logger.info("capture_already_active")
            return "capture_already_active"
        case .busyOtherMachine:
            status = "Another machine is being inspected or captured. Finish it before switching."
            FTMSLog.logger.info("capture_rejected_other_machine_busy")
            return "capture_rejected_other_machine_busy"
        case .connect, .reuseConnection, .joinInspection:
            break
        }
        liveFeed.begin(machineID: id)
        captureSaveErrorCode = nil
        captureSaveErrorDomain = nil
        status = "Capture button tapped. Saving the request…"
        guard recordCapture(id: id, event: "capture_button_tapped",
                            detail: "The app received the Capture live FTMS data action.") else { return "capture_save_failed" }
        guard recordCapture(id: id, event: "capture_requested",
                            detail: "Connection plan: \(String(describing: plan)).") else { return "capture_save_failed" }
        captureRequested = true
        if plan == .joinInspection {
            status = "Using the inspection already in progress. Capture will start when it finishes."
            guard recordCapture(id: id, event: "capture_joined_inspection") else {
                return "capture_save_failed"
            }
            FTMSLog.logger.info("capture_joined_inspection")
            return "capture_joined_inspection"
        }
        verify(id)
        if verifyingID == nil {
            captureRequested = false
            recordCapture(id: id, event: "capture_failed",
                          detail: "Could not start verification. Check Bluetooth and rescan the machine.")
        }
        return liveFeed.records.last?.event ?? "capture_request_pending"
    }

    func stopCapture() {
        guard let id = capturingID else { return }
        let didSave = recordCapture(id: id, event: "capture_stopped",
                                    detail: "Live value callbacks this session: \(sessionValueCount)")
        capturingID = nil
        captureRequested = false
        if let peripheral = peripherals[id] {
            for characteristic in captureCharacteristics where characteristic.isNotifying {
                peripheral.setNotifyValue(false, for: characteristic)
            }
        }
        captureCharacteristics = []
        if didSave { status = "Capture stopped. Bluetooth remains connected while this screen is open." }
        FTMSLog.logger.info("capture_stopped count=\(self.captureCount)")
    }

    @discardableResult
    func loadCapture(for id: UUID) -> Bool {
        do {
            let records = try captureStore.load(machineID: id)
            captureCount = records.count
            recentCapture = Array(records.suffix(30))
            FTMSLog.logger.info("capture_loaded count=\(records.count)")
            return true
        } catch {
            status = "Saved FTMS capture could not be read. Existing data was not changed."
            FTMSLog.logger.error("capture_load_failed")
            return false
        }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state == .poweredOn, wantsScan, !central.isScanning {
            start()
        } else if central.state != .poweredOn {
            if let id = verifyingID ?? capturingID, captureRequested || capturingID != nil {
                recordCapture(id: id, event: "bluetooth_unavailable",
                              detail: "Bluetooth state: \(central.state.rawValue)")
            }
            if let verifyingID, let peripheral = peripherals[verifyingID] {
                failVerification(peripheral, reason: "bluetooth_became_unavailable")
            }
            isScanning = false
            status = "Bluetooth is unavailable. Turn it on and allow GymTracker access."
            FTMSLog.logger.info("bluetooth_unavailable state=\(central.state.rawValue)")
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let id = peripheral.identifier
        peripherals[id] = peripheral
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String)
            ?? peripheral.name ?? "Unnamed FTMS machine"
        if let index = machines.firstIndex(where: { $0.id == id }) {
            machines[index].rssi = RSSI.intValue
            machines[index].name = name
            machines[index].advertisementFields = Self.advertisementFields(advertisementData)
        } else {
            machines.append(FTMSDiscovery(id: id, name: name, rssi: RSSI.intValue,
                                          advertisementFields: Self.advertisementFields(advertisementData)))
            FTMSLog.logger.info("machine_discovered count=\(self.machines.count)")
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard verifyingID == peripheral.identifier else { return }
        beginServiceDiscovery(peripheral, newlyConnected: true)
    }

    private func beginServiceDiscovery(_ peripheral: CBPeripheral, newlyConnected: Bool = false) {
        if captureRequested {
            if newlyConnected, !recordCapture(id: peripheral.identifier, event: "connected") { return }
            guard recordCapture(id: peripheral.identifier, event: "service_discovery_requested",
                                detail: "Requested FTMS (1826) and Device Information (180A).") else { return }
        }
        status = "Connected. Reading FTMS capabilities…"
        peripheral.discoverServices([serviceUUID, deviceInformationUUID])
        FTMSLog.logger.info("machine_connected")
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral,
                        error: Error?) {
        failVerification(peripheral, reason: "connection_failed", error: error)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral,
                        error: Error?) {
        if capturingID == peripheral.identifier {
            recordCapture(id: peripheral.identifier, event: "disconnected",
                          detail: "Live value callbacks: \(sessionValueCount); \(error?.localizedDescription ?? "no Bluetooth error supplied")")
            capturingID = nil
            captureCharacteristics = []
            status = "Machine disconnected. Captured records were saved."
            FTMSLog.logger.info("capture_disconnected error=\(error != nil)")
        }
        if verifyingID == peripheral.identifier {
            failVerification(peripheral, reason: "disconnected_before_verification", error: error)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard verifyingID == peripheral.identifier else { return }
        if captureRequested {
            guard recordCapture(id: peripheral.identifier, event: "service_discovery_completed",
                                detail: "count=\(peripheral.services?.count ?? 0); error=\(error?.localizedDescription ?? "none")") else { return }
        }
        guard error == nil,
              let services = peripheral.services,
              services.contains(where: { $0.uuid == serviceUUID }) else {
            failVerification(peripheral, reason: "service_discovery_failed", error: error)
            central?.cancelPeripheralConnection(peripheral)
            return
        }
        pendingServices = Set(services.map { $0.uuid.uuidString })
        for service in services {
            if captureRequested {
                guard recordCapture(id: peripheral.identifier, event: "characteristic_discovery_requested",
                                    characteristic: service.uuid.uuidString) else { return }
            }
            if service.uuid == serviceUUID {
                peripheral.discoverCharacteristics(nil, for: service)
            } else if service.uuid == deviceInformationUUID {
                peripheral.discoverCharacteristics(captureRequested ? nil : [CBUUID(string: "2A29"), CBUUID(string: "2A24")], for: service)
            } else {
                pendingServices.remove(service.uuid.uuidString)
            }
        }
        FTMSLog.logger.info("services_discovered count=\(services.count)")
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService,
                    error: Error?) {
        guard verifyingID == peripheral.identifier else { return }
        if captureRequested {
            guard recordCapture(id: peripheral.identifier, event: "characteristic_discovery_completed",
                                characteristic: service.uuid.uuidString,
                                detail: "count=\(service.characteristics?.count ?? 0); error=\(error?.localizedDescription ?? "none")") else { return }
        }
        if service.uuid == serviceUUID, (error != nil || service.characteristics == nil) {
            failVerification(peripheral, reason: "ftms_characteristic_discovery_failed", error: error)
            central?.cancelPeripheralConnection(peripheral)
            return
        }
        let characteristics = service.characteristics ?? []
        if captureRequested, let error {
            captureDiscoveryErrors.append("\(service.uuid.uuidString): \(error.localizedDescription)")
        }
        if captureRequested { captureCharacteristics.append(contentsOf: characteristics) }
        if service.uuid == serviceUUID {
            let uuids = Set(characteristics.map { $0.uuid.uuidString })
            if let index = machines.firstIndex(where: { $0.id == peripheral.identifier }) {
                machines[index].kind = FTMSMachineKind.classify(uuids)
            }
            let dataNames = ["2ACD": "Treadmill data", "2ACE": "Cross trainer data",
                             "2ACF": "Step climber data", "2AD0": "Stair climber data",
                             "2AD1": "Rower data", "2AD2": "Indoor bike data"]
            inspection.dataCharacteristics = characteristics.compactMap { dataNames[$0.uuid.uuidString] }.sorted()
            inspection.hasTrainingStatus = uuids.contains("2AD3")
            inspection.hasMachineStatus = uuids.contains("2ADA")
            inspection.hasControlPoint = uuids.contains("2AD9")
            inspection.hasSpeedRange = uuids.contains("2AD4")
            inspection.hasInclinationRange = uuids.contains("2AD5")
            FTMSLog.logger.info("ftms_characteristics_discovered count=\(characteristics.count)")
        } else {
            FTMSLog.logger.info("device_information_discovered count=\(characteristics.count) error=\(error != nil)")
        }
        for characteristic in characteristics where ["2ACC", "2A29", "2A24"].contains(characteristic.uuid.uuidString) {
            guard characteristic.properties.contains(.read) else { continue }
            pendingReads.insert(characteristic.uuid.uuidString)
            if captureRequested {
                guard recordCapture(id: peripheral.identifier, event: "inspection_read_requested",
                                    characteristic: characteristic.uuid.uuidString) else { return }
            }
            peripheral.readValue(for: characteristic)
        }
        pendingServices.remove(service.uuid.uuidString)
        completeInspectionIfReady(peripheral)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic,
                    error: Error?) {
        if capturingID == peripheral.identifier {
            let value = error == nil ? characteristic.value : nil
            if value != nil { sessionValueCount += 1 }
            let detail: String?
            if characteristic.uuid.uuidString == "2ACC", let value,
               let features = FTMSFeatures(data: value) {
                detail = "Measurements: \(features.measurements.joined(separator: ", ")); target flags: 0x\(String(features.rawTargetFlags, radix: 16).uppercased())"
            } else if ["2A24", "2A25", "2A26", "2A27", "2A28", "2A29"].contains(characteristic.uuid.uuidString),
                      let value {
                detail = Self.machineText(value)
            } else {
                detail = error?.localizedDescription
            }
            recordCapture(id: peripheral.identifier, event: "value",
                          characteristic: characteristic.uuid.uuidString,
                          detail: detail, value: value)
            return
        }
        guard verifyingID == peripheral.identifier else { return }
        let uuid = characteristic.uuid.uuidString
        if captureRequested {
            guard recordCapture(id: peripheral.identifier, event: "inspection_value",
                                characteristic: uuid,
                                detail: error?.localizedDescription ?? (characteristic.value == nil ? "No value returned." : nil),
                                value: error == nil ? characteristic.value : nil) else { return }
        }
        guard pendingReads.remove(uuid) != nil else { return }
        if error == nil, let value = characteristic.value {
            switch uuid {
            case "2ACC": inspection.features = FTMSFeatures(data: value)
            case "2A29": inspection.manufacturer = Self.machineText(value)
            case "2A24": inspection.model = Self.machineText(value)
            default: break
            }
        }
        FTMSLog.logger.info("inspection_read_completed field=\(uuid, privacy: .public) success=\(error == nil && characteristic.value != nil)")
        completeInspectionIfReady(peripheral)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic,
                    error: Error?) {
        guard capturingID == peripheral.identifier else { return }
        recordCapture(id: peripheral.identifier,
                      event: characteristic.isNotifying ? "subscribed" : "subscription_failed",
                      characteristic: characteristic.uuid.uuidString,
                      detail: error?.localizedDescription)
    }

    private static func machineText(_ data: Data) -> String? {
        guard let value = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else { return nil }
        return value
    }

    private func completeInspectionIfReady(_ peripheral: CBPeripheral) {
        guard pendingServices.isEmpty, pendingReads.isEmpty,
              verifyingID == peripheral.identifier else { return }
        if let index = machines.firstIndex(where: { $0.id == peripheral.identifier }) {
            machines[index].inspection = inspection
            machines[index].isVerified = true
            machines[index].verificationFailed = false
            FTMSLog.logger.info("machine_inspected type=\(self.machines[index].kind.rawValue, privacy: .public) feature_read=\(self.inspection.features != nil) manufacturer_read=\(self.inspection.manufacturer != nil) model_read=\(self.inspection.model != nil)")
        }
        let shouldCapture = captureRequested
        if shouldCapture {
            guard recordCapture(id: peripheral.identifier, event: "inspection_completed",
                                detail: "FTMS type: \(machines.first(where: { $0.id == peripheral.identifier })?.kind.rawValue ?? "unknown"); characteristics: \(captureCharacteristics.count)") else { return }
        }
        finishVerification()
        if shouldCapture {
            beginCapture(peripheral)
        } else {
            status = "Inspection complete. This machine remains connected while the screen is open; you can start capture now."
            FTMSLog.logger.info("inspection_connection_retained")
        }
    }

    private func beginCapture(_ peripheral: CBPeripheral) {
        let id = peripheral.identifier
        central?.stopScan()
        isScanning = false
        wantsScan = false
        capturingID = id
        captureRequested = false
        sessionValueCount = 0
        captureCharacteristics = (peripheral.services ?? []).flatMap { $0.characteristics ?? [] }
        guard loadCapture(for: id) else {
            capturingID = nil
            central?.cancelPeripheralConnection(peripheral)
            return
        }
        recordCapture(id: id, event: "capture_started",
                      detail: "Connected and inspected. Workout values may require the machine to be running.")
        guard capturingID == id else { return }
        for service in peripheral.services ?? [] {
            recordCapture(id: id, event: "service_discovered", characteristic: service.uuid.uuidString)
        }
        for error in captureDiscoveryErrors {
            recordCapture(id: id, event: "discovery_error", detail: error)
        }
        if let machine = machines.first(where: { $0.id == id }) {
            recordCapture(id: id, event: "advertisement", detail: "name=\(machine.name); RSSI=\(machine.rssi); iPhoneBluetoothID=\(id.uuidString)")
            for (key, value) in machine.advertisementFields.sorted(by: { $0.key < $1.key }) {
                recordCapture(id: id, event: "advertisement_field", characteristic: key, detail: value)
            }
        }
        for characteristic in captureCharacteristics {
            let uuid = characteristic.uuid.uuidString
            let service = characteristic.service?.uuid.uuidString ?? "unknown"
            let properties = characteristic.properties
            recordCapture(id: id, event: "characteristic_discovered", characteristic: uuid,
                          detail: "service=\(service); properties=\(properties.rawValue)")
            guard capturingID == id else { break }
            if properties.contains(.read) {
                recordCapture(id: id, event: "read_requested", characteristic: uuid)
                peripheral.readValue(for: characteristic)
            }
            if properties.contains(.notify) || properties.contains(.indicate) {
                recordCapture(id: id, event: "subscription_requested", characteristic: uuid)
                peripheral.setNotifyValue(true, for: characteristic)
            }
        }
        if capturingID == id {
            status = "Connected. Waiting for live FTMS values; start the machine workout, then tap Stop capture when done."
            FTMSLog.logger.info("capture_started characteristics=\(self.captureCharacteristics.count)")
        }
    }

    @discardableResult
    private func recordCapture(id: UUID, event: String, characteristic: String? = nil,
                               detail: String? = nil, value: Data? = nil) -> Bool {
        let record = FTMSCaptureRecord(machineID: id, event: event, characteristic: characteristic,
                                       detail: detail, valueHex: value?.map { String(format: "%02X", $0) }.joined())
        liveFeed.append(record)
        do {
            try captureStore.append(record)
            captureCount += 1
            recentCapture.append(record)
            if recentCapture.count > 30 { recentCapture.removeFirst() }
            FTMSLog.logger.info("capture_record_saved event=\(event, privacy: .public) field=\(characteristic ?? "none", privacy: .public) byte_count=\(value?.count ?? 0)")
            return true
        } catch {
            let nsError = error as NSError
            captureSaveErrorCode = nsError.code
            captureSaveErrorDomain = nsError.domain
            liveFeed.append(FTMSCaptureRecord(machineID: id, event: "capture_save_failed",
                                              detail: "Could not save \(event): \(nsError.domain) code \(nsError.code)."))
            capturingID = nil
            captureRequested = false
            if verifyingID == id { finishVerification() }
            if let peripheral = peripherals[id] { central?.cancelPeripheralConnection(peripheral) }
            status = "FTMS capture stopped: the local log could not be saved (error \(nsError.code))."
            FTMSLog.logger.error("capture_save_failed event=\(event, privacy: .public) domain=\(nsError.domain, privacy: .public) code=\(nsError.code)")
            return false
        }
    }

    private static func advertisementFields(_ data: [String: Any]) -> [String: String] {
        var fields: [String: String] = [:]
        if let manufacturer = data[CBAdvertisementDataManufacturerDataKey] as? Data {
            fields["manufacturer_data"] = manufacturer.map { String(format: "%02X", $0) }.joined()
        }
        if let services = data[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] {
            fields["service_uuids"] = services.map(\.uuidString).joined(separator: ",")
        }
        if let services = data[CBAdvertisementDataOverflowServiceUUIDsKey] as? [CBUUID] {
            fields["overflow_service_uuids"] = services.map(\.uuidString).joined(separator: ",")
        }
        if let services = data[CBAdvertisementDataSolicitedServiceUUIDsKey] as? [CBUUID] {
            fields["solicited_service_uuids"] = services.map(\.uuidString).joined(separator: ",")
        }
        if let serviceData = data[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data] {
            for (uuid, value) in serviceData {
                fields["service_data_\(uuid.uuidString)"] = value.map { String(format: "%02X", $0) }.joined()
            }
        }
        if let connectable = data[CBAdvertisementDataIsConnectable] as? NSNumber {
            fields["connectable"] = connectable.boolValue ? "yes" : "no"
        }
        if let transmitPower = data[CBAdvertisementDataTxPowerLevelKey] as? NSNumber {
            fields["transmit_power"] = transmitPower.stringValue
        }
        return fields
    }

    private func failVerification(_ peripheral: CBPeripheral, reason: String, error: Error? = nil) {
        guard verifyingID == peripheral.identifier else { return }
        let wasCapture = captureRequested
        if wasCapture {
            let code = error.map { "\(($0 as NSError).domain) code \(($0 as NSError).code)" } ?? "no Bluetooth error supplied"
            recordCapture(id: peripheral.identifier, event: "capture_failed",
                          detail: "Stage: \(reason); \(code)")
        }
        if let index = machines.firstIndex(where: { $0.id == peripheral.identifier }) {
            machines[index].verificationFailed = true
        }
        finishVerification()
        captureRequested = false
        status = wasCapture
            ? "FTMS capture could not start (\(reason)). Open Saved FTMS captures for the diagnostic, keep the machine awake, and try again."
            : "Could not verify the FTMS service. Keep the machine awake and try again."
        FTMSLog.logger.error("machine_verification_failed reason=\(reason, privacy: .public) capture_requested=\(wasCapture) code=\((error as NSError?)?.code ?? -1)")
    }

    private func finishVerification() {
        verificationTimeout?.cancel()
        verificationTimeout = nil
        verifyingID = nil
        pendingServices = []
        pendingReads = []
    }
}
