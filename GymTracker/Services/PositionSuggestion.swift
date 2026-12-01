import Foundation

enum PositionSelectionMethod: String, CaseIterable, Sendable {
    case manual
    case scan
    case suggest

    var displayName: String {
        switch self {
        case .manual: return "Manual"
        case .scan: return "Scan machine code"
        case .suggest: return "Suggest a position"
        }
    }
}

/// The stable position fields used by the pure matching and suggestion rules.
struct PositionRecord: Equatable, Identifiable, Sendable {
    let id: UUID
    let name: String
    let code: String?
    let usualActivity: ActivityType?
    var isRetired = false
}

struct PositionActivityLog: Equatable, Sendable {
    let visitID: UUID
    let positionID: UUID
    let activity: ActivityType
    let weekday: Int
    let date: Date

    init(visitID: UUID = UUID(), positionID: UUID, activity: ActivityType,
         weekday: Int, date: Date) {
        self.visitID = visitID
        self.positionID = positionID
        self.activity = activity
        self.weekday = weekday
        self.date = date
    }
}

enum PositionMatcher {
    static func normalizedCode(_ code: String) -> String {
        code.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func matches(code: String, positions: [PositionRecord]) -> [PositionRecord] {
        let normalized = normalizedCode(code)
        guard !normalized.isEmpty else { return [] }
        return positions.filter {
            !$0.isRetired && $0.code.map(normalizedCode) == normalized
        }.sorted {
            $0.name == $1.name ? $0.id.uuidString < $1.id.uuidString : $0.name < $1.name
        }
    }
}

struct ActivitySuggestion: Equatable, Sendable {
    enum Reason: Equatable, Sendable {
        case sameWeekday
        case otherDays
        case usualActivity
    }

    let activity: ActivityType
    let reason: Reason
}

struct PositionSuggestion: Equatable, Sendable {
    let positionID: UUID
    let activity: ActivityType
    let matchingVisits: Int
}

enum PositionSuggester {
    static func activity(for positionID: UUID, history: [PositionActivityLog],
                         weekday: Int, usualActivity: ActivityType?,
                         excludingVisitID: UUID? = nil) -> ActivitySuggestion? {
        let positionLogs = history.filter {
            $0.positionID == positionID && $0.visitID != excludingVisitID
        }
        let weekdayLogs = positionLogs.filter { $0.weekday == weekday }
        if let activity = mostFrequentActivity(in: weekdayLogs) {
            return ActivitySuggestion(activity: activity, reason: .sameWeekday)
        }
        if let activity = mostFrequentActivity(in: positionLogs) {
            return ActivitySuggestion(activity: activity, reason: .otherDays)
        }
        return usualActivity.map { ActivitySuggestion(activity: $0, reason: .usualActivity) }
    }

    static func position(from positions: [PositionRecord], history: [PositionActivityLog],
                         weekday: Int, excludingVisitID: UUID? = nil) -> PositionSuggestion? {
        var counts: [(position: PositionRecord, logs: [PositionActivityLog])] = []
        for position in positions where !position.isRetired {
            let logs = history.filter {
                $0.positionID == position.id && $0.weekday == weekday && $0.visitID != excludingVisitID
            }
            if Set(logs.map(\.visitID)).count >= 2 { counts.append((position: position, logs: logs)) }
        }
        counts.sort {
            let firstVisits = Set($0.logs.map(\.visitID)).count
            let secondVisits = Set($1.logs.map(\.visitID)).count
            if firstVisits != secondVisits { return firstVisits > secondVisits }
            return $0.position.id.uuidString < $1.position.id.uuidString
        }
        guard let best = counts.first else { return nil }
        let bestVisits = Set(best.logs.map(\.visitID)).count
        guard counts.count == 1 || bestVisits > Set(counts[1].logs.map(\.visitID)).count else { return nil }
        guard let activity = mostFrequentActivity(in: best.logs) else { return nil }
        return PositionSuggestion(positionID: best.position.id, activity: activity,
                                  matchingVisits: bestVisits)
    }

    private static func mostFrequentActivity(in logs: [PositionActivityLog]) -> ActivityType? {
        let grouped = Dictionary(grouping: logs, by: \.activity)
        return grouped.keys.sorted { first, second in
            let firstLogs = grouped[first] ?? []
            let secondLogs = grouped[second] ?? []
            if firstLogs.count != secondLogs.count { return firstLogs.count > secondLogs.count }
            let firstDate = firstLogs.map(\.date).max() ?? .distantPast
            let secondDate = secondLogs.map(\.date).max() ?? .distantPast
            return firstDate == secondDate ? first.rawValue < second.rawValue : firstDate > secondDate
        }.first
    }
}

struct ActivitySegmentSnapshot: Equatable, Sendable {
    let id: UUID
    let positionID: UUID
    let activity: ActivityType
    let startTime: Date
}

struct ActivitySegmentChange: Equatable, Sendable {
    let closed: ActivitySegmentSnapshot?
    let started: ActivitySegmentSnapshot
}

struct ActivitySessionCore: Equatable, Sendable {
    private(set) var active: ActivitySegmentSnapshot?
    private(set) var paused: (positionID: UUID, activity: ActivityType)?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.active == rhs.active && lhs.paused?.positionID == rhs.paused?.positionID
            && lhs.paused?.activity == rhs.paused?.activity
    }

    mutating func start(positionID: UUID, activity: ActivityType, at date: Date) -> ActivitySegmentChange {
        let closed = active
        let started = ActivitySegmentSnapshot(id: UUID(), positionID: positionID,
                                              activity: activity, startTime: date)
        active = started
        paused = nil
        return ActivitySegmentChange(closed: closed, started: started)
    }

    mutating func pause() -> ActivitySegmentSnapshot? {
        guard let active else { return nil }
        paused = (active.positionID, active.activity)
        self.active = nil
        return active
    }

    mutating func resume(at date: Date) -> ActivitySegmentSnapshot? {
        guard let paused else { return nil }
        return start(positionID: paused.positionID, activity: paused.activity, at: date).started
    }

    mutating func finish() -> ActivitySegmentSnapshot? {
        let closed = active
        active = nil
        paused = nil
        return closed
    }

    mutating func restore(_ segment: ActivitySegmentSnapshot?) {
        active = segment
        paused = nil
    }
}
