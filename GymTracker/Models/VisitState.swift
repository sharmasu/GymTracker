//
//  VisitState.swift
//  GymTracker
//
//  Pure Swift (Foundation only) — compiles on iOS and Linux.
//
//  Holds the in/out state enum plus the framework-free value types the pure
//  logic core works on (VisitSnapshot, RegionEvent, DurationMath). SwiftData
//  `Visit` objects are converted to `VisitSnapshot` before analysis so the
//  logic can be unit-tested without SwiftData.
//

import Foundation

/// Whether a session is currently open. Only `AppState` mutates this.
enum VisitState: String, Codable, Sendable {
    case checkedOut
    case checkedIn
}

/// Geofence events delivered by `LocationService`.
enum RegionEvent: String, Codable, Sendable {
    case entered
    case exited
}

/// Immutable, framework-free view of a visit.
struct VisitSnapshot: Equatable, Hashable, Codable, Sendable, Identifiable {
    var id: UUID
    var gymId: UUID
    var checkInTime: Date
    var checkOutTime: Date?
    var streakDay: Int

    init(id: UUID = UUID(), gymId: UUID, checkInTime: Date,
                checkOutTime: Date? = nil, streakDay: Int = 0) {
        self.id = id
        self.gymId = gymId
        self.checkInTime = checkInTime
        self.checkOutTime = checkOutTime
        self.streakDay = streakDay
    }

    var isOpen: Bool { checkOutTime == nil }

    /// nil while the visit is open.
    var duration: TimeInterval? {
        DurationMath.duration(checkIn: checkInTime, checkOut: checkOutTime)
    }
}

/// Immutable value used by CSV export without depending on SwiftData.
struct ZoneEventSnapshot: Equatable, Sendable {
    var id: UUID
    var visitId: UUID
    var zoneId: UUID
    var activityTypeRaw: String
    var startTime: Date
    var endTime: Date?
    var confidence: Double
    var sourceRaw: String

    var duration: TimeInterval? {
        DurationMath.duration(checkIn: startTime, checkOut: endTime)
    }
}

/// Duration helpers. A visit that crosses midnight is attributed to its
/// check-in day; its duration is simply checkOut - checkIn.
enum DurationMath {

    /// Completed duration in seconds, nil if still open. Clock skew (checkout
    /// before check-in) is clamped to 0 rather than going negative.
    static func duration(checkIn: Date, checkOut: Date?) -> TimeInterval? {
        guard let checkOut else { return nil }
        return max(0, checkOut.timeIntervalSince(checkIn))
    }

    /// Live elapsed time for the checked-in ticker.
    static func elapsed(since checkIn: Date, now: Date) -> TimeInterval {
        max(0, now.timeIntervalSince(checkIn))
    }

    /// "1h 05m" / "42m" / "0m"
    static func shortString(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded(.down)) / 60
        let h = total / 60, m = total % 60
        return h > 0 ? "\(h)h \(String(format: "%02d", m))m" : "\(m)m"
    }

    /// "01:05:09" for the live ticker.
    static func tickerString(_ seconds: TimeInterval) -> String {
        let s = Int(seconds.rounded(.down))
        return String(format: "%02d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
    }

    /// Hours with one decimal, e.g. 12.5
    static func hours(_ seconds: TimeInterval) -> Double {
        (seconds / 360).rounded() / 10
    }

    /// True when a completed visit spans more than one calendar day.
    static func crossesMidnight(checkIn: Date, checkOut: Date?, calendar: Calendar) -> Bool {
        guard let checkOut else { return false }
        return !calendar.isDate(checkIn, inSameDayAs: checkOut)
    }
}
