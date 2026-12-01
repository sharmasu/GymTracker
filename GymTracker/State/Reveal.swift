//
//  Reveal.swift
//  GymTracker
//
//  Pure Swift (Foundation only) — compiles on iOS and Linux.
//
//  Computes the variable-reward check-out reveal (FR-S2), the personal-stats
//  rollups used by StatsScreen (FR-S6), the first-check-in projection
//  (FR-S8), and CSV export. Everything here works on `VisitSnapshot`, never
//  on SwiftData objects, so it is unit-testable on Linux.
//

import Foundation

// MARK: - Reveal

struct Reveal: Equatable, Identifiable, Sendable {
    enum Insight: Equatable, Sendable {
        case firstVisit
        case longestEver
        case longestWeekday(String)         // "Tuesday"
        case earliestCheckIn
        case nthVisitThisMonth(Int)
    }

    var id: UUID { visitId }
    var visitId: UUID
    var duration: TimeInterval
    var isPersonalBest: Bool
    var streakCount: Int
    var visitNumberThisMonth: Int
    var insight: Insight

    /// One-line, mirror-not-guilt copy.
    var insightLine: String {
        switch insight {
        case .firstVisit:                return "First visit logged. Day one of your streak."
        case .longestEver:               return "Your longest session ever."
        case .longestWeekday(let day):   return "Your longest \(day) ever."
        case .earliestCheckIn:           return "Your earliest check-in ever."
        case .nthVisitThisMonth(let n):  return "Your \(Ordinal.string(n)) visit this month."
        }
    }

    static let weekdayNames = ["Sunday", "Monday", "Tuesday", "Wednesday",
                               "Thursday", "Friday", "Saturday"]

    /// Picks the single most notable insight for a just-closed visit.
    ///
    /// Priority: first visit → longest ever → longest for this weekday →
    /// earliest check-in (time of day) → Nth visit this month.
    /// `history` may or may not contain `visit`; it is excluded by id.
    /// Only completed visits count as comparison points.
    static func compute(for visit: VisitSnapshot, history: [VisitSnapshot],
                        streak: Int, calendar: Calendar) -> Reveal {
        let duration = visit.duration ?? 0
        let others = history.filter { $0.id != visit.id && $0.duration != nil }

        let nthThisMonth = history.filter {
            $0.id != visit.id && calendar.isDate($0.checkInTime, equalTo: visit.checkInTime, toGranularity: .month)
        }.count + 1

        func make(_ insight: Insight, pb: Bool) -> Reveal {
            Reveal(visitId: visit.id, duration: duration, isPersonalBest: pb,
                   streakCount: streak, visitNumberThisMonth: nthThisMonth, insight: insight)
        }

        guard !others.isEmpty else { return make(.firstVisit, pb: false) }

        let longestPrior = others.compactMap(\.duration).max() ?? 0
        if duration > longestPrior { return make(.longestEver, pb: true) }

        let weekday = calendar.component(.weekday, from: visit.checkInTime)
        let sameWeekday = others.filter { calendar.component(.weekday, from: $0.checkInTime) == weekday }
        if let best = sameWeekday.compactMap(\.duration).max(), duration > best {
            return make(.longestWeekday(weekdayNames[(weekday - 1) % 7]), pb: false)
        }

        let myMinute = minuteOfDay(visit.checkInTime, calendar)
        let earliestPrior = others.map { minuteOfDay($0.checkInTime, calendar) }.min() ?? Int.max
        if myMinute < earliestPrior { return make(.earliestCheckIn, pb: false) }

        return make(.nthVisitThisMonth(nthThisMonth), pb: false)
    }

    static func minuteOfDay(_ date: Date, _ calendar: Calendar) -> Int {
        let c = calendar.dateComponents([.hour, .minute], from: date)
        return (c.hour ?? 0) * 60 + (c.minute ?? 0)
    }
}

enum Ordinal {
    static func string(_ n: Int) -> String {
        let tens = (n / 10) % 10, ones = n % 10
        let suffix: String
        if tens == 1 { suffix = "th" }
        else {
            switch ones {
            case 1: suffix = "st"
            case 2: suffix = "nd"
            case 3: suffix = "rd"
            default: suffix = "th"
            }
        }
        return "\(n)\(suffix)"
    }
}

// MARK: - Stats rollups (StatsScreen)

struct MonthlyRollup: Equatable, Sendable {
    var visits: Int
    var totalSeconds: TimeInterval
    var averageSeconds: TimeInterval?        // nil when no completed visits
    var totalHours: Double { DurationMath.hours(totalSeconds) }
}

struct PersonalBests: Equatable, Sendable {
    var longestSession: VisitSnapshot?
    var earliestCheckIn: VisitSnapshot?
    var longestStreak: Int
}

enum VisitStats {
    static func monthly(_ visits: [VisitSnapshot], containing date: Date, calendar: Calendar) -> MonthlyRollup {
        let inMonth = visits.filter { calendar.isDate($0.checkInTime, equalTo: date, toGranularity: .month) }
        let durations = inMonth.compactMap(\.duration)
        let total = durations.reduce(0, +)
        return MonthlyRollup(visits: inMonth.count, totalSeconds: total,
                             averageSeconds: durations.isEmpty ? nil : total / Double(durations.count))
    }

    /// Distinct local gym days per weekday, index 0 = Sunday ... 6 = Saturday.
    static func weekdayHeatmap(_ visits: [VisitSnapshot], calendar: Calendar) -> [Int] {
        var buckets = Array(repeating: 0, count: 7)
        let days = Set(visits.map { calendar.startOfDay(for: $0.checkInTime) })
        for day in days {
            buckets[calendar.component(.weekday, from: day) - 1] += 1
        }
        return buckets
    }

    /// Heat level 0...4 for each bucket, relative to the busiest day.
    static func heatLevels(_ buckets: [Int]) -> [Int] {
        let peak = buckets.max() ?? 0
        guard peak > 0 else { return buckets.map { _ in 0 } }
        return buckets.map { $0 == 0 ? 0 : max(1, Int((Double($0) / Double(peak) * 4).rounded())) }
    }

    static func personalBests(_ visits: [VisitSnapshot], calendar: Calendar) -> PersonalBests {
        let completed = visits.filter { $0.duration != nil }
        let longest = completed.max { ($0.duration ?? 0) < ($1.duration ?? 0) }
        let earliest = visits.min {
            Reveal.minuteOfDay($0.checkInTime, calendar) < Reveal.minuteOfDay($1.checkInTime, calendar)
        }
        return PersonalBests(longestSession: longest, earliestCheckIn: earliest,
                             longestStreak: visits.map(\.streakDay).max() ?? 0)
    }
}

// MARK: - First-check-in projection (FR-S8)

enum Projection {
    /// Minimum window used for pace so a single day-1 visit doesn't project
    /// an absurd "30 visits this month".
    static let minimumWindowDays = 7

    /// Projected visits for the month containing `now`, at the current pace.
    /// pace = visitsSoFar / max(daysElapsed, 7); never below visitsSoFar.
    static func monthlyVisits(visitsSoFar: Int, now: Date, calendar: Calendar) -> Int {
        guard visitsSoFar > 0,
              let range = calendar.range(of: .day, in: .month, for: now) else { return 0 }
        let daysInMonth = range.count
        let dayOfMonth = calendar.component(.day, from: now)
        let window = max(dayOfMonth, minimumWindowDays)
        let projected = Int((Double(visitsSoFar) / Double(window) * Double(daysInMonth)).rounded())
        return max(projected, visitsSoFar)
    }

    static func message(visitsSoFar: Int, now: Date, calendar: Calendar) -> String? {
        let n = monthlyVisits(visitsSoFar: visitsSoFar, now: now, calendar: calendar)
        guard n > 0 else { return nil }
        return "If you keep this pace, you'll hit \(n) visit\(n == 1 ? "" : "s") this month."
    }
}

// MARK: - CSV export

enum CSVExport {
    static let visitHeader = ["visit_id", "gym", "check_in", "check_out", "duration_minutes", "streak_day"]

    static func escape(_ field: String) -> String {
        if field.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" }) {
            return "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return field
    }

    static func table(header: [String], rows: [[String]]) -> String {
        ([header] + rows).map { $0.map(escape).joined(separator: ",") }.joined(separator: "\n") + "\n"
    }

    static func visits(_ visits: [VisitSnapshot], gymName: (UUID) -> String) -> String {
        let iso = ISO8601DateFormatter()
        let rows = visits.sorted { $0.checkInTime < $1.checkInTime }.map { v -> [String] in
            [v.id.uuidString,
             gymName(v.gymId),
             iso.string(from: v.checkInTime),
             v.checkOutTime.map { iso.string(from: $0) } ?? "",
             v.duration.map { String(Int(($0 / 60).rounded())) } ?? "",
             String(v.streakDay)]
        }
        return table(header: visitHeader, rows: rows)
    }

    static let zoneEventHeader = ["event_id", "visit_id", "zone_id", "activity", "start_time",
                                  "end_time", "duration_minutes", "confidence", "source"]

    static func zoneEvents(_ events: [ZoneEventSnapshot]) -> String {
        let iso = ISO8601DateFormatter()
        let rows = events.sorted {
            $0.startTime == $1.startTime ? $0.id.uuidString < $1.id.uuidString
                                          : $0.startTime < $1.startTime
        }.map { event -> [String] in
            [event.id.uuidString,
             event.visitId.uuidString,
             event.zoneId.uuidString,
             event.activityTypeRaw,
             iso.string(from: event.startTime),
             event.endTime.map { iso.string(from: $0) } ?? "",
             event.duration.map { String(Int(($0 / 60).rounded())) } ?? "",
             String(event.confidence),
             event.sourceRaw]
        }
        return table(header: zoneEventHeader, rows: rows)
    }
}
