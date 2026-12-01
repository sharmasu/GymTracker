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
