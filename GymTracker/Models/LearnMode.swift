import Foundation

struct LearnSample: Codable, Equatable {
    var time: Date
    var steps: Int?
    var latitude: Double?
    var longitude: Double?
    /// Core Location's reported radius of uncertainty, in meters.
    var horizontalAccuracy: Double?
    var locationAgeSeconds: Double?
}

struct LearnSession: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var visitID: UUID
    var startedAt: Date
    var endedAt: Date?
    /// Set when a previously active session is found after process restart.
    var wasInterrupted: Bool?
    var positionID: UUID?
    var samples: [LearnSample] = []

    init(visitID: UUID, startedAt: Date, positionID: UUID? = nil) {
        self.visitID = visitID
        self.startedAt = startedAt
        self.positionID = positionID
    }
}

enum LearnSessionMerge {
    static func reassign(_ sessions: [LearnSession], from sourceIDs: Set<UUID>,
                         to targetID: UUID) -> [LearnSession] {
        sessions.map { session in
            var copy = session
            if sourceIDs.contains(copy.visitID) { copy.visitID = targetID }
            return copy
        }
    }
}

enum LearningInterpretation: String, Codable, Equatable {
    case needsMoreData
    case walkingPattern
    case inconclusive
}

enum LearningAnalyzer {
    static func overlapsExistingActivity(_ events: [ZoneEventSnapshot],
                                         from start: Date, to end: Date) -> Bool {
        events.contains { $0.startTime < end && ($0.endTime ?? .distantFuture) > start }
    }

    /// A few valid coordinates are diagnostic only; they never identify an indoor machine.
    static func usableLocationCount(_ samples: [LearnSample]) -> Int {
        samples.filter(isUsableLocation).count
    }

    static func isUsableLocation(_ sample: LearnSample) -> Bool {
        guard let latitude = sample.latitude, let longitude = sample.longitude else { return false }
        return (-90...90).contains(latitude) && (-180...180).contains(longitude) &&
            (sample.horizontalAccuracy ?? .infinity) > 0 &&
            (sample.horizontalAccuracy ?? .infinity) <= 10 &&
            (sample.locationAgeSeconds ?? .infinity) >= 0 &&
            (sample.locationAgeSeconds ?? .infinity) <= 6
    }

    /// Never join location fixes across a long collection gap.
    static func pathSegments(_ samples: [LearnSample]) -> [[LearnSample]] {
        let fixes = samples.filter(isUsableLocation).sorted { $0.time < $1.time }
        var segments: [[LearnSample]] = []
        for fix in fixes {
            if let last = segments.last?.last,
               fix.time.timeIntervalSince(last.time) <= 30 {
                segments[segments.count - 1].append(fix)
            } else {
                segments.append([fix])
            }
        }
        return segments
    }

    static func interpret(_ session: LearnSession) -> LearningInterpretation {
        guard (session.endedAt ?? session.samples.last?.time ?? session.startedAt)
                .timeIntervalSince(session.startedAt) >= 15 * 60 else {
            return .needsMoreData
        }

        // Pedometer counts are cumulative from session start. Reconciliation can
        // append an older query after newer live updates, so array order is not time order.
        if (session.samples.compactMap(\.steps).max() ?? 0) >= 500 {
            return .walkingPattern
        }
        return .inconclusive
    }
}

/// Separate local file avoids a migration of saved visits and position records.
struct LearnSessionStore {
    var url: URL

    static var defaultURL: URL {
        URL.applicationSupportDirectory.appending(path: "LearnSessions.json")
    }

    func load() throws -> [LearnSession] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try JSONDecoder().decode([LearnSession].self, from: Data(contentsOf: url))
    }

    func save(_ sessions: [LearnSession]) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try JSONEncoder().encode(sessions).write(to: url, options: .atomic)
        #if os(iOS)
        try FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: url.path)
        #endif
    }
}
