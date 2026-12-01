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

/// A shake is only a check-in shortcut while the existing Home action is available.
enum ShakeCheckInGate {
    static func canCheckIn(appIsActive: Bool, homeIsVisible: Bool,
                           visitState: VisitState, hasGym: Bool) -> Bool {
        appIsActive && homeIsVisible && visitState == .checkedOut && hasGym
    }
}

/// Recognizes a deliberate back-and-forth movement from gravity-free acceleration samples.
struct ShakeMotionDetector {
    private var lastPeak: (x: Double, y: Double, z: Double, time: TimeInterval)?
    private var reversals = 0
    private var lastTriggerTime: TimeInterval = -.infinity

    mutating func ingest(x: Double, y: Double, z: Double, at time: TimeInterval) -> Bool {
        guard x * x + y * y + z * z >= 1.0 else { return false }
        guard time - lastTriggerTime >= 2 else { return false }

        guard let previous = lastPeak, time >= previous.time,
              time - previous.time <= 0.8 else {
            lastPeak = (x, y, z, time)
            reversals = 0
            return false
        }

        let dotProduct = x * previous.x + y * previous.y + z * previous.z
        guard dotProduct < -0.5 else { return false }

        lastPeak = (x, y, z, time)
        reversals += 1
        guard reversals >= 2 else { return false }

        lastTriggerTime = time
        lastPeak = nil
        reversals = 0
        return true
    }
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

enum VisitMergeError: Error, Equatable, LocalizedError {
    case notEnoughVisits
    case openVisit
    case differentDay
    case differentGym
    case invalidTime
    case visitNotFound
    case learnModeActive

    var errorDescription: String? {
        switch self {
        case .notEnoughVisits: "Select at least two visits."
        case .openVisit: "Check out before merging these visits."
        case .differentDay: "Only visits from the same local calendar day can be merged."
        case .differentGym: "Only visits to the same gym can be merged."
        case .invalidTime: "A visit has an invalid check-in or check-out time."
        case .visitNotFound: "A selected visit could not be found. Reopen visit history and try again."
        case .learnModeActive: "Stop Learn Mode before merging visits."
        }
    }
}

struct VisitMergePlan {
    let primaryID: UUID
    let sourceIDs: [UUID]
    let checkIn: Date
    let checkOut: Date

    init(_ visits: [VisitSnapshot], calendar: Calendar) throws {
        guard visits.count >= 2 else { throw VisitMergeError.notEnoughVisits }
        let sorted = visits.sorted {
            $0.checkInTime == $1.checkInTime ? $0.id.uuidString < $1.id.uuidString
                                             : $0.checkInTime < $1.checkInTime
        }
        let first = sorted[0]
        guard sorted.allSatisfy({ $0.gymId == first.gymId }) else { throw VisitMergeError.differentGym }
        guard sorted.allSatisfy({ calendar.isDate($0.checkInTime, inSameDayAs: first.checkInTime) }) else {
            throw VisitMergeError.differentDay
        }
        guard sorted.allSatisfy({ $0.checkOutTime != nil }) else { throw VisitMergeError.openVisit }
        guard sorted.allSatisfy({ ($0.checkOutTime ?? .distantPast) > $0.checkInTime }) else {
            throw VisitMergeError.invalidTime
        }
        primaryID = first.id
        sourceIDs = sorted.dropFirst().map(\.id)
        checkIn = first.checkInTime
        checkOut = sorted.compactMap(\.checkOutTime).max() ?? first.checkInTime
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
