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
        try? context.save()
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
