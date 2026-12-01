//
//  Visit.swift
//  GymTracker
//
//  SwiftData model (iOS 17+). Apple-only. Duration is computed, never stored.
//  Pure logic operates on `VisitSnapshot` (VisitState.swift); use `.snapshot`.
//

import Foundation
import SwiftData

@Model
final class Visit {
    @Attribute(.unique) var id: UUID
    var gymId: UUID
    var checkInTime: Date
    var checkOutTime: Date?
    /// Streak length (in days) including this visit, frozen at check-in time.
    var streakDay: Int
    /// "geofence" | "manual" | "siri" — how the visit was opened.
    var checkInSource: String
    var checkOutSource: String?
    /// Optional private note about this gym visit. Nil keeps older visits readable.
    var note: String?

    init(id: UUID = UUID(), gymId: UUID, checkInTime: Date = .now,
         streakDay: Int = 0, checkInSource: String = "manual") {
        self.id = id
        self.gymId = gymId
        self.checkInTime = checkInTime
        self.streakDay = streakDay
        self.checkInSource = checkInSource
        self.note = nil
    }

    /// nil while the visit is open.
    var duration: TimeInterval? {
        DurationMath.duration(checkIn: checkInTime, checkOut: checkOutTime)
    }

    var isOpen: Bool { checkOutTime == nil }

    var snapshot: VisitSnapshot {
        VisitSnapshot(id: id, gymId: gymId, checkInTime: checkInTime,
                      checkOutTime: checkOutTime, streakDay: streakDay)
    }
}
