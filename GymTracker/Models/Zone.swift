//
//  Zone.swift
//  GymTracker
//
//  SwiftData model (iOS 17+). Apple-only.
//  A named area or machine inside a gym (e.g. "Turf", "Treadmill 3").
//

import Foundation
import SwiftData

@Model
final class Zone {
    @Attribute(.unique) var id: UUID
    var gymId: UUID
    var name: String
    /// Existing machine barcode or QR payload; nil for areas without a code.
    var machineCode: String?
    var usualActivityRaw: String?
    /// Retirement keeps the ID available to historical activity events.
    var retiredAt: Date?
    /// Preserved from the original schema for compatibility with saved data.
    var beaconUUID: UUID?

    init(id: UUID = UUID(), gymId: UUID, name: String, beaconUUID: UUID? = nil,
         machineCode: String? = nil, usualActivity: ActivityType? = nil) {
        self.id = id
        self.gymId = gymId
        self.name = name
        self.machineCode = machineCode
        self.usualActivityRaw = usualActivity?.rawValue
        self.retiredAt = nil
        self.beaconUUID = beaconUUID
    }

    var usualActivity: ActivityType? {
        get { usualActivityRaw.map(ActivityType.init(raw:)) }
        set { usualActivityRaw = newValue?.rawValue }
    }

    var isRetired: Bool { retiredAt != nil }

    var record: PositionRecord {
        PositionRecord(id: id, name: name, code: machineCode,
                       usualActivity: usualActivity, isRetired: isRetired)
    }
}
