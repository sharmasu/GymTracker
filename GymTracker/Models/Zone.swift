//
//  Zone.swift
//  GymTracker
//
//  SwiftData model (iOS 17+). Apple-only.
//  A named area inside a gym (e.g. "Turf", "Cardio row"). Zone-level
//  positioning (3–5 m) via beacons / Wi-Fi is a future feature.
//

import Foundation
import SwiftData

@Model
final class Zone {
    @Attribute(.unique) var id: UUID
    var gymId: UUID
    var name: String
    /// Future: iBeacon proximity UUID for zone detection.
    var beaconUUID: UUID?

    init(id: UUID = UUID(), gymId: UUID, name: String, beaconUUID: UUID? = nil) {
        self.id = id
        self.gymId = gymId
        self.name = name
        self.beaconUUID = beaconUUID
    }
}
