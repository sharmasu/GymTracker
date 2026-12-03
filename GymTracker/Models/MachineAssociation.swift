import Foundation

enum FTMSMachineKind: String, Codable, Equatable, Sendable {
    case treadmill
    case indoorBike
    case rower
    case crossTrainer
    case stairClimber
    case other

    static func classify(_ characteristicUUIDs: Set<String>) -> FTMSMachineKind {
        let uuids = Set(characteristicUUIDs.map { $0.uppercased() })
        if uuids.contains("2ACD") { return .treadmill }
        if uuids.contains("2AD2") { return .indoorBike }
        if uuids.contains("2AD1") { return .rower }
        if uuids.contains("2ACE") { return .crossTrainer }
        if uuids.contains("2AD0") { return .stairClimber }
        return .other
    }

    var displayName: String {
        switch self {
        case .treadmill: return "Treadmill"
        case .indoorBike: return "Indoor bike"
        case .rower: return "Rower"
        case .crossTrainer: return "Cross trainer"
        case .stairClimber: return "Stair climber"
        case .other: return "Fitness machine"
        }
    }
}

/// The two little-endian 32-bit fields in the FTMS Fitness Machine Feature characteristic.
struct FTMSFeatures: Equatable, Sendable {
    let rawMachineFlags: UInt32
    let rawTargetFlags: UInt32

    init?(data: Data) {
        guard data.count == 8 else { return nil }
        let bytes = Array(data)
        rawMachineFlags = (0..<4).reduce(UInt32(0)) { value, offset in
            value | (UInt32(bytes[offset]) << (offset * 8))
        }
        rawTargetFlags = (0..<4).reduce(UInt32(0)) { value, offset in
            value | (UInt32(bytes[offset + 4]) << (offset * 8))
        }
    }

    var measurements: [String] {
        let labels = [
            "Average speed", "Cadence", "Total distance", "Inclination",
            "Elevation gain", "Pace", "Step count", "Resistance level",
            "Stride count", "Energy", "Heart rate", "Metabolic equivalent",
            "Elapsed time", "Remaining time", "Power", "Force on belt",
            "User data retention"
        ]
        return labels.enumerated().compactMap { bit, label in
            (rawMachineFlags & (UInt32(1) << bit)) != 0 ? label : nil
        }
    }
}

enum MachineIdentity: Codable, Equatable, Sendable {
    case ftms(UUID)
    case nfc(String)

    static func normalizedNFC(_ text: String) -> String? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.count <= 256,
              !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            return nil
        }
        return value
    }
}

struct MachineAssociation: Codable, Equatable, Identifiable, Sendable {
    var id: UUID = UUID()
    var positionID: UUID
    var identity: MachineIdentity
}

struct MachineAssociationStore: Sendable {
    var url: URL

    static var defaultURL: URL {
        URL.applicationSupportDirectory.appending(path: "MachineAssociations.json")
    }

    func load() throws -> [MachineAssociation] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try JSONDecoder().decode([MachineAssociation].self, from: Data(contentsOf: url))
    }

    func save(_ associations: [MachineAssociation]) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try JSONEncoder().encode(associations).write(to: url, options: .atomic)
        #if os(iOS)
        try FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: url.path)
        #endif
    }
}

/// Physical blocks in the gym, numbered left to right and then top to bottom.
/// A Bluetooth ID is assigned only after the user confirms the physical machine.
struct MachineGridLayout: Codable, Equatable, Sendable {
    private(set) var rows: Int
    private(set) var columns: Int
    private(set) var assignments: [Int: UUID] = [:]
    private(set) var names: [Int: String] = [:]

    init(rows: Int = 2, columns: Int = 2) {
        self.rows = min(max(rows, 1), 8)
        self.columns = min(max(columns, 1), 8)
    }

    var slotNumbers: [Int] { Array(1...(rows * columns)) }

    mutating func resize(rows: Int, columns: Int) {
        self.rows = min(max(rows, 1), 8)
        self.columns = min(max(columns, 1), 8)
        assignments = assignments.filter { $0.key <= self.rows * self.columns }
        names = names.filter { $0.key <= self.rows * self.columns }
    }

    func machineID(at slot: Int) -> UUID? {
        slotNumbers.contains(slot) ? assignments[slot] : nil
    }

    func slot(for machineID: UUID) -> Int? {
        assignments.first { $0.value == machineID && slotNumbers.contains($0.key) }?.key
    }

    func name(at slot: Int) -> String? { names[slot] }

    mutating func assign(_ machineID: UUID, to slot: Int, name: String? = nil) {
        guard slotNumbers.contains(slot) else { return }
        if let oldSlot = self.slot(for: machineID) { names.removeValue(forKey: oldSlot) }
        assignments = assignments.filter { $0.value != machineID }
        assignments[slot] = machineID
        names[slot] = name
    }

    mutating func removeAssignment(at slot: Int) {
        assignments.removeValue(forKey: slot)
        names.removeValue(forKey: slot)
    }
}

struct MachineGridStore: Sendable {
    var url: URL

    static var defaultURL: URL {
        URL.applicationSupportDirectory.appending(path: "MachineGrid.json")
    }

    func load() throws -> MachineGridLayout {
        guard FileManager.default.fileExists(atPath: url.path) else { return MachineGridLayout() }
        return try JSONDecoder().decode(MachineGridLayout.self, from: Data(contentsOf: url))
    }

    func save(_ layout: MachineGridLayout) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(layout).write(to: url, options: .atomic)
        #if os(iOS)
        try FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: url.path)
        #endif
    }
}

struct FTMSCaptureRecord: Codable, Identifiable, Sendable {
    var id: UUID = UUID()
    var machineID: UUID
    var time: Date = .now
    var event: String
    var characteristic: String?
    var detail: String?
    var valueHex: String?

    var characteristicName: String {
        guard let characteristic else { return "Machine" }
        let names = [
            "2ACC": "Fitness machine features", "2ACD": "Treadmill data",
            "2ACE": "Cross trainer data", "2ACF": "Step climber data",
            "2AD0": "Stair climber data", "2AD1": "Rower data",
            "2AD2": "Indoor bike data", "2AD3": "Training status",
            "2AD4": "Supported speed range", "2AD5": "Supported inclination range",
            "2AD6": "Supported resistance range", "2AD7": "Supported heart rate range",
            "2AD8": "Supported power range", "2AD9": "Fitness machine control point",
            "2ADA": "Fitness machine status", "2A24": "Model number",
            "2A25": "Serial number", "2A26": "Firmware revision",
            "2A27": "Hardware revision", "2A28": "Software revision",
            "2A29": "Manufacturer name"
        ]
        return names[characteristic] ?? characteristic
    }
}

struct FTMSInteractionSummary: Identifiable, Equatable {
    let id: UUID
    let lastEventAt: Date
    let recordCount: Int
    let displayName: String
}

struct FTMSInteractionEvent: Equatable {
    let machineID: UUID
    let time: Date
}

enum FTMSCapturePlan: Equatable {
    case connect
    case reuseConnection
    case joinInspection
    case alreadyCapturing
    case busyOtherMachine

    static func decide(machineID: UUID, verifyingID: UUID?, capturingID: UUID?,
                       isConnected: Bool) -> Self {
        if capturingID == machineID { return .alreadyCapturing }
        if verifyingID == machineID { return .joinInspection }
        if capturingID != nil || verifyingID != nil { return .busyOtherMachine }
        return isConnected ? .reuseConnection : .connect
    }
}

/// Decoded fields used by the live treadmill screen. The Woodway sample
/// advertises heart rate and MET but omits those two bytes before elapsed time.
/// Keep that timer explicitly inferred and never present its bytes as a pulse.
struct FTMSTreadmillReading: Equatable {
    let speedKPH: Double?
    let averageSpeedKPH: Double?
    let distanceMeters: Int?
    let inclinePercent: Double?
    let positiveElevationMeters: Double?
    let negativeElevationMeters: Double?
    let heartRateBPM: Int?
    let elapsedSeconds: Int?
    let elapsedIsInferred: Bool
    let isStandardLength: Bool

    init?(hex: String) {
        let characters = Array(hex)
        guard characters.count.isMultiple(of: 2) else { return nil }
        let bytes = stride(from: 0, to: characters.count, by: 2).compactMap {
            UInt8(String(characters[$0...($0 + 1)]), radix: 16)
        }
        guard bytes.count == characters.count / 2, bytes.count >= 2 else { return nil }

        func word(at index: Int) -> Int? {
            guard bytes.count >= index + 2 else { return nil }
            return Int(bytes[index]) | (Int(bytes[index + 1]) << 8)
        }
        func distance(at index: Int) -> Int? {
            guard bytes.count >= index + 3 else { return nil }
            return Int(bytes[index]) | (Int(bytes[index + 1]) << 8)
                | (Int(bytes[index + 2]) << 16)
        }

        let flags = Int(bytes[0]) | (Int(bytes[1]) << 8)
        var offset = 2
        var speed: Double?
        var averageSpeed: Double?
        var totalDistance: Int?
        var incline: Double?
        var positiveElevation: Double?
        var negativeElevation: Double?

        if flags & 0x0001 == 0 {
            speed = word(at: offset).map { Double($0) / 100 }
            offset += 2
        }
        if flags & 0x0002 != 0 {
            averageSpeed = word(at: offset).map { Double($0) / 100 }
            offset += 2
        }
        if flags & 0x0004 != 0 {
            totalDistance = distance(at: offset)
            offset += 3
        }
        if flags & 0x0008 != 0 {
            incline = word(at: offset).map { Double(Int16(bitPattern: UInt16($0))) / 10 }
            offset += 4 // Inclination and ramp angle always travel together.
        }
        if flags & 0x0010 != 0 {
            positiveElevation = word(at: offset).map { Double($0) / 10 }
            negativeElevation = word(at: offset + 2).map { Double($0) / 10 }
            offset += 4
        }
        if flags & 0x0020 != 0 { offset += 2 } // Instantaneous pace
        if flags & 0x0040 != 0 { offset += 2 } // Average pace
        if flags & 0x0080 != 0 { offset += 5 } // Energy total, per hour, per minute

        let beforeHeartRate = offset
        if flags & 0x0100 != 0 { offset += 1 }
        if flags & 0x0200 != 0 { offset += 1 }
        let elapsedOffset = offset
        if flags & 0x0400 != 0 { offset += 2 }
        if flags & 0x0800 != 0 { offset += 2 }
        if flags & 0x1000 != 0 { offset += 4 }
        let complete = bytes.count == offset

        speedKPH = speed
        averageSpeedKPH = averageSpeed
        distanceMeters = totalDistance
        inclinePercent = incline
        positiveElevationMeters = positiveElevation
        negativeElevationMeters = negativeElevation
        isStandardLength = complete
        heartRateBPM = complete && flags & 0x0100 != 0
            ? Int(bytes[beforeHeartRate]) : nil

        // This observed 28-byte Woodway variant ends with a two-byte timer.
        // The flags instead imply two preceding heart rate and MET bytes.
        let woodwayTimerOnly = flags == 0x07FE && bytes.count == beforeHeartRate + 2
        elapsedIsInferred = woodwayTimerOnly
        elapsedSeconds = complete && flags & 0x0400 != 0
            ? word(at: elapsedOffset)
            : woodwayTimerOnly ? word(at: beforeHeartRate) : nil
    }
}

enum FTMSDisplayUnits: String, CaseIterable {
    case metric
    case imperial

    var speedSymbol: String { self == .metric ? "km/h" : "mph" }
    var distanceSymbol: String { self == .metric ? "km" : "mi" }
    var elevationSymbol: String { self == .metric ? "m" : "ft" }

    func speed(fromKPH value: Double) -> Double {
        self == .metric ? value : value / 1.609344
    }

    func distance(fromMeters value: Double) -> Double {
        self == .metric ? value / 1000 : value / 1609.344
    }

    func elevation(fromMeters value: Double) -> Double {
        self == .metric ? value : value * 3.280839895
    }
}

struct FTMSTreadmillSummary {
    let count: Int
    let latestSpeedKPH: Double?
    let latestDistanceMeters: Int?
    let latestReading: FTMSTreadmillReading?

    init(records: [FTMSCaptureRecord]) {
        let values = records.filter {
            $0.event == "value" && $0.characteristic == "2ACD" && $0.valueHex != nil
        }
        count = values.count
        latestReading = values.last?.valueHex.flatMap(FTMSTreadmillReading.init(hex:))
        latestSpeedKPH = latestReading?.speedKPH
        latestDistanceMeters = latestReading?.distanceMeters
    }
}

struct FTMSInteractionLogEntry: Identifiable, Equatable {
    enum Source: String {
        case app
        case bluetooth
    }

    let id: String
    let time: Date
    let source: Source
    let event: String
    let details: [String: String]
}

enum FTMSInteractionLog {
    static func entries(machineID: UUID, analytics: [AnalyticsRecord],
                        captures: [FTMSCaptureRecord]) -> [FTMSInteractionLogEntry] {
        let appEntries = analytics
            .filter { $0.payload["machine_id"].flatMap(UUID.init(uuidString:)) == machineID }
            .sorted { $0.timestamp < $1.timestamp }
            .enumerated().map { index, record in
                FTMSInteractionLogEntry(
                    id: "app-\(index)", time: record.timestamp, source: .app,
                    event: record.eventName,
                    details: record.payload.filter { $0.key != "machine_id" })
            }
        let bluetoothEntries = captures.filter { $0.machineID == machineID }.map { record in
            var details: [String: String] = [:]
            if let characteristic = record.characteristic {
                details["characteristic"] = "\(record.characteristicName) (\(characteristic))"
            }
            if let detail = record.detail { details["detail"] = detail }
            if let value = record.valueHex { details["value_hex"] = value }
            return FTMSInteractionLogEntry(
                id: "bluetooth-\(record.id.uuidString)", time: record.time,
                source: .bluetooth, event: record.event, details: details)
        }
        return (appEntries + bluetoothEntries).sorted {
            if $0.time != $1.time { return $0.time > $1.time }
            return $0.source.rawValue < $1.source.rawValue
        }
    }
}

enum FTMSCaptureOutcome: Equatable {
    case connectionPending
    case captureFailed
    case noWorkoutCharacteristic
    case subscriptionPending
    case subscriptionFailed
    case subscribedNoWorkoutData
    case workoutDataReceived

    var explanation: String {
        switch self {
        case .connectionPending:
            return "The saved log has a capture request but no completed live connection. Check later events or retry near the machine."
        case .captureFailed:
            return "The connection or inspection failed. The event details below show the stage and error."
        case .noWorkoutCharacteristic:
            return "The connection started, but no FTMS workout data stream was found in this capture."
        case .subscriptionPending:
            return "The app requested workout updates, but the log has no subscription confirmation."
        case .subscriptionFailed:
            return "The machine did not accept the workout data subscription. Check the error below."
        case .subscribedNoWorkoutData:
            return "The workout data subscription succeeded, but no workout values were captured. Try while the machine workout is running."
        case .workoutDataReceived:
            return "The machine sent at least one FTMS workout value in this capture."
        }
    }
}

enum FTMSCaptureReview {
    private static let workoutDataFields: Set<String> = ["2ACD", "2ACE", "2ACF", "2AD0", "2AD1", "2AD2"]

    static func summaries(_ records: [FTMSCaptureRecord],
                          interactionEvents: [FTMSInteractionEvent] = []) -> [FTMSInteractionSummary] {
        let grouped = Dictionary(grouping: records, by: \.machineID)
        let allIDs = Set(grouped.keys).union(interactionEvents.map(\.machineID))
        return allIDs.map { machineID in
            let machineRecords = grouped[machineID] ?? []
            let latestRecord = machineRecords.map(\.time).max() ?? .distantPast
            let latestAnalytics = interactionEvents.filter { $0.machineID == machineID }
                .map(\.time).max() ?? .distantPast
            let name = machineRecords.filter { $0.event == "advertisement" }
                .max { $0.time < $1.time }?.detail
                .flatMap { detail -> String? in
                    guard detail.hasPrefix("name="), let end = detail.range(of: "; RSSI=") else { return nil }
                    return String(detail[detail.index(detail.startIndex, offsetBy: 5)..<end.lowerBound])
                }
            return FTMSInteractionSummary(id: machineID, lastEventAt: max(latestRecord, latestAnalytics),
                                          recordCount: machineRecords.count,
                                          displayName: name ?? "Machine \(machineID.uuidString.prefix(8))")
        }.sorted { $0.lastEventAt > $1.lastEventAt }
    }

    static func outcome(_ records: [FTMSCaptureRecord]) -> FTMSCaptureOutcome {
        let latestStart = records.lastIndex { $0.event == "capture_button_tapped" } ?? 0
        let attempt = Array(records.dropFirst(latestStart))
        if attempt.contains(where: { $0.event == "value" && workoutDataFields.contains($0.characteristic ?? "") && $0.valueHex != nil }) {
            return .workoutDataReceived
        }
        if attempt.contains(where: { $0.event == "capture_failed" || $0.event == "bluetooth_unavailable" || $0.event == "capture_save_failed" }) {
            return .captureFailed
        }
        guard attempt.contains(where: { $0.event == "capture_started" }) else { return .connectionPending }
        if attempt.contains(where: { $0.event == "subscription_failed" && workoutDataFields.contains($0.characteristic ?? "") }) {
            return .subscriptionFailed
        }
        if attempt.contains(where: { $0.event == "subscribed" && workoutDataFields.contains($0.characteristic ?? "") }) {
            return .subscribedNoWorkoutData
        }
        if attempt.contains(where: { $0.event == "subscription_requested" && workoutDataFields.contains($0.characteristic ?? "") }) {
            return .subscriptionPending
        }
        return .noWorkoutCharacteristic
    }
}

/// In-memory view of the current capture; the append-only file keeps the full history.
struct FTMSLiveFeed {
    private(set) var machineID: UUID?
    private(set) var records: [FTMSCaptureRecord] = []

    mutating func begin(machineID: UUID) {
        self.machineID = machineID
        records = []
    }

    mutating func append(_ record: FTMSCaptureRecord) {
        guard record.machineID == machineID else { return }
        records.append(record)
        if records.count > 100 { records.removeFirst(records.count - 100) }
    }
}

/// Append-only local evidence. Each completed line survives a later interrupted capture.
struct FTMSCaptureStore: Sendable {
    var url: URL

    static var defaultURL: URL {
        URL.applicationSupportDirectory.appending(path: "FTMSCapture.jsonl")
    }

    func append(_ record: FTMSCaptureRecord) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !manager.fileExists(atPath: url.path) {
            try Data().write(to: url, options: .atomic)
            #if os(iOS)
            try manager.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                      ofItemAtPath: url.path)
            #endif
        }
        var line = try JSONEncoder().encode(record)
        line.append(0x0A)
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: line)
        try handle.close()
    }

    func load(machineID: UUID) throws -> [FTMSCaptureRecord] {
        try loadAll().filter { $0.machineID == machineID }
    }

    func loadAll() throws -> [FTMSCaptureRecord] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let data = try Data(contentsOf: url)
        return try data.split(separator: 0x0A).map { line in
            try JSONDecoder().decode(FTMSCaptureRecord.self, from: Data(line))
        }
    }
}
