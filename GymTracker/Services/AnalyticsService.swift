//
//  AnalyticsService.swift
//  GymTracker
//
//  Seam: local append-only event log. MVP = let it grow. Retention is a
//  future extension: `purge(olderThan:)` is one function + a where-clause,
//  no schema migration. Nothing ever leaves the device.
//
//  Layout: pure core (record type, protocol, in-memory buffer, spy double)
//  first; the SwiftData-backed store is Apple-only.
//

import Foundation

// MARK: - Pure core

struct AnalyticsRecord: Equatable, Codable, Sendable {
    var timestamp: Date
    var eventName: String
    var payload: [String: String]
}

/// Durable, coordinate-free evidence for every automatic or manual checkout path.
struct CheckoutTrace: Sendable {
    enum Stage: String, Sendable {
        case regionExit = "region_exit"
        case outsideReported = "outside_reported"
        case countdownStarted = "countdown_started"
        case countdownCanceled = "countdown_canceled"
        case deadlineChecked = "deadline_checked"
        case drivingChecked = "driving_checked"
        case checkoutRequested = "checkout_requested"
        case checkoutSaved = "checkout_saved"
        case checkoutSaveFailed = "checkout_save_failed"
    }

    let visitID: UUID
    let stage: Stage
    let isOutside: Bool
    var isDriving: Bool?
    var deadline: Date?
    var source: String?

    func record(in analytics: AnalyticsService) {
        var payload = ["visit_id": visitID.uuidString,
                       "stage": stage.rawValue,
                       "outside": String(isOutside)]
        if let isDriving { payload["driving"] = String(isDriving) }
        if let deadline { payload["deadline"] = ISO8601DateFormatter().string(from: deadline) }
        if let source { payload["source"] = source }
        analytics.log("checkout_trace", payload)
    }
}

enum AnalyticsRetention {
    /// Rows strictly older than this are purged.
    static func cutoff(olderThanDays days: Int, now: Date) -> Date {
        now.addingTimeInterval(-Double(days) * 86_400)
    }

    static func encode(_ payload: [String: String]) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(payload)) ?? Data("{}".utf8)
    }

    static func decode(_ data: Data) -> [String: String] {
        (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }
}

protocol AnalyticsService: AnyObject {
    /// Append one event. Never mutates or deletes existing rows.
    func log(_ name: String, _ payload: [String: String])
    /// FUTURE retention hook (not called in the MVP). Deletes rows older than
    /// `days` relative to `now`; returns the number removed.
    @discardableResult
    func purge(olderThan days: Int, now: Date) -> Int
}

extension AnalyticsService {
    func log(_ name: String) { log(name, [:]) }
}

/// Records the UI action independently of the FTMS capture file, which may fail to open.
enum FTMSCaptureDiagnostics {
    static func recordTap(machineID: UUID, in analytics: AnalyticsService) {
        analytics.log("ftms_capture_tapped", ["machine_id": machineID.uuidString])
    }

    static func recordImmediateResult(machineID: UUID, event: String,
                                      errorDomain: String?, errorCode: Int?,
                                      in analytics: AnalyticsService) {
        var payload = ["machine_id": machineID.uuidString, "event": event]
        if let errorDomain { payload["error_domain"] = errorDomain }
        if let errorCode { payload["error_code"] = String(errorCode) }
        analytics.log("ftms_capture_immediate_result", payload)
    }
}

/// A user-initiated support export. Stable aliases preserve correlation without
/// sharing local UUIDs, gym coordinates, notes, membership data, or BLE bytes.
struct SupportDiagnosticReport: Codable {
    struct Event: Codable {
        let time: Date
        let name: String
        let details: [String: String]
    }

    struct VisitEntry: Codable {
        let visit: String
        let checkIn: Date
        let checkOut: Date?
        let durationSeconds: TimeInterval?
    }

    struct ActivityEntry: Codable {
        let visit: String?
        let type: String
        let startedAt: Date
        let endedAt: Date?
        let confidence: Double
        let source: String
    }

    struct MachineEntry: Codable {
        let machine: String
        let time: Date
        let event: String
        let characteristic: String?
        let byteCount: Int?
    }

    struct LearnEntry: Codable {
        let visit: String?
        let startedAt: Date
        let endedAt: Date?
        let sampleCount: Int
        let maximumSteps: Int?
        let interpretation: String
    }

    let schemaVersion: Int
    let generatedAt: Date
    let appVersion: String
    let rangeStart: Date?
    let analytics: [Event]
    let visits: [VisitEntry]
    let activities: [ActivityEntry]
    let ftms: [MachineEntry]
    let learnMode: [LearnEntry]

    private static let safePayloadKeys: Set<String> = [
        "action", "authorization", "auto_enabled", "confidence", "count", "deadline",
        "driving", "error_code", "error_domain", "event", "inside", "outside", "radius",
        "reason", "result", "source", "stage", "status", "streak"
    ]

    static func build(analytics: [AnalyticsRecord], visits: [VisitSnapshot],
                      activities: [ZoneEventSnapshot], ftms: [FTMSCaptureRecord],
                      learnSessions: [LearnSession], from start: Date?,
                      generatedAt: Date, appVersion: String) -> Self {
        let selectedAnalytics = analytics.filter { record in
            start.map { record.timestamp >= $0 } ?? true
        }
        let selectedVisits = visits.filter { visit in
            start.map { (visit.checkOutTime ?? generatedAt) >= $0 } ?? true
        }.sorted { $0.checkInTime < $1.checkInTime }
        let selectedActivities = activities.filter { activity in
            start.map { (activity.endTime ?? generatedAt) >= $0 } ?? true
        }.sorted { $0.startTime < $1.startTime }
        let selectedFTMS = ftms.filter { record in
            start.map { $0 <= record.time } ?? true
        }.sorted { $0.time < $1.time }
        let selectedLearn = learnSessions.filter { session in
            start.map { (session.endedAt ?? generatedAt) >= $0 } ?? true
        }.sorted { $0.startedAt < $1.startedAt }

        let visitAliases = Dictionary(uniqueKeysWithValues: selectedVisits.enumerated().map {
            ($0.element.id, "visit-\($0.offset + 1)")
        })
        let machineIDs = Set(selectedFTMS.map(\.machineID)).union(
            selectedAnalytics.compactMap { $0.payload["machine_id"].flatMap(UUID.init(uuidString:)) }
        ).sorted { $0.uuidString < $1.uuidString }
        let machineAliases = Dictionary(uniqueKeysWithValues: machineIDs.enumerated().map {
            ($0.element, "machine-\($0.offset + 1)")
        })

        let events = selectedAnalytics.sorted { $0.timestamp < $1.timestamp }.map { record in
            var details = record.payload.filter { safePayloadKeys.contains($0.key) }
            if let id = record.payload["machine_id"].flatMap(UUID.init(uuidString:)) {
                details["machine"] = machineAliases[id]
            }
            if let id = record.payload["visit_id"].flatMap(UUID.init(uuidString:)) {
                details["visit"] = visitAliases[id]
            }
            return Event(time: record.timestamp, name: record.eventName, details: details)
        }
        let visitEntries = selectedVisits.map { visit in
            VisitEntry(visit: visitAliases[visit.id] ?? "visit", checkIn: visit.checkInTime,
                       checkOut: visit.checkOutTime, durationSeconds: visit.duration)
        }
        let activityEntries = selectedActivities.map { activity in
            ActivityEntry(visit: visitAliases[activity.visitId], type: activity.activityTypeRaw,
                          startedAt: activity.startTime, endedAt: activity.endTime,
                          confidence: activity.confidence, source: activity.sourceRaw)
        }
        let machineEntries = selectedFTMS.map { record in
            MachineEntry(machine: machineAliases[record.machineID] ?? "machine", time: record.time,
                         event: record.event, characteristic: record.characteristic,
                         byteCount: record.valueHex.map { $0.count / 2 })
        }
        let learnEntries = selectedLearn.map { session in
            LearnEntry(visit: visitAliases[session.visitID], startedAt: session.startedAt,
                       endedAt: session.endedAt, sampleCount: session.samples.count,
                       maximumSteps: session.samples.compactMap(\.steps).max(),
                       interpretation: LearningAnalyzer.interpret(session).rawValue)
        }
        return Self(schemaVersion: 1, generatedAt: generatedAt, appVersion: appVersion,
                    rangeStart: start, analytics: events, visits: visitEntries,
                    activities: activityEntries, ftms: machineEntries, learnMode: learnEntries)
    }

    func encodedJSON() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }
}

/// Pure, thread-safe append-only buffer. Used on Linux tests and as a
/// fallback when the SwiftData store can't be opened.
final class InMemoryAnalyticsBuffer: AnalyticsService {
    private let lock = NSLock()
    private var storage: [AnalyticsRecord] = []
    private let clock: () -> Date

    init(clock: @escaping () -> Date = Date.init) {
        self.clock = clock
    }

    var records: [AnalyticsRecord] {
        lock.lock(); defer { lock.unlock() }
        return storage
    }

    var count: Int { records.count }

    func log(_ name: String, _ payload: [String: String]) {
        let record = AnalyticsRecord(timestamp: clock(), eventName: name, payload: payload)
        lock.lock(); storage.append(record); lock.unlock()
    }

    @discardableResult
    func purge(olderThan days: Int, now: Date) -> Int {
        let cutoff = AnalyticsRetention.cutoff(olderThanDays: days, now: now)
        lock.lock(); defer { lock.unlock() }
        let before = storage.count
        storage.removeAll { $0.timestamp < cutoff }
        return before - storage.count
    }
}

/// Test double: records every call for assertions.
final class SpyAnalyticsService: AnalyticsService {
    private(set) var logged: [(name: String, payload: [String: String])] = []
    private(set) var purgeCalls: [Int] = []

    var names: [String] { logged.map(\.name) }

    func log(_ name: String, _ payload: [String: String]) { logged.append((name, payload)) }

    @discardableResult
    func purge(olderThan days: Int, now: Date) -> Int { purgeCalls.append(days); return 0 }
}

// MARK: - Apple implementation (SwiftData)

#if (canImport(SwiftData) || GT_FORCE_APPLE) && !GT_PURE_TESTS
import SwiftData
import OSLog

private enum AnalyticsLog {
    static let logger = Logger(subsystem: "GymTracker", category: "Analytics")
}

/// Append-only log table.
@Model
final class AnalyticsEvent {
    var timestamp: Date
    var eventName: String
    var payload: Data           // JSON-encoded [String: String]

    init(timestamp: Date = .now, eventName: String, payload: [String: String]) {
        self.timestamp = timestamp
        self.eventName = eventName
        self.payload = AnalyticsRetention.encode(payload)
    }

    var payloadDictionary: [String: String] { AnalyticsRetention.decode(payload) }
}

/// SwiftData-backed local buffer. Must be used from the main actor (same
/// context as AppState).
final class SwiftDataAnalyticsService: AnalyticsService {
    private let context: ModelContext

    init(context: ModelContext) {
        self.context = context
    }

    func log(_ name: String, _ payload: [String: String]) {
        context.insert(AnalyticsEvent(eventName: name, payload: payload))
        do {
            try context.save()
        } catch {
            AnalyticsLog.logger.error("analytics_save_failed event=\(name, privacy: .public) code=\((error as NSError).code)")
        }
    }

    @discardableResult
    func purge(olderThan days: Int, now: Date) -> Int {
        let cutoff = AnalyticsRetention.cutoff(olderThanDays: days, now: now)
        let predicate = #Predicate<AnalyticsEvent> { $0.timestamp < cutoff }
        let count = (try? context.fetchCount(FetchDescriptor(predicate: predicate))) ?? 0
        try? context.delete(model: AnalyticsEvent.self, where: predicate)
        try? context.save()
        return count
    }
}
#endif
