//
//  ZoneEvent.swift
//  GymTracker
//
//  SwiftData model (iOS 17+). Apple-only.
//  Enum-typed fields are stored as raw Strings so new ActivityType /
//  ZoneEventSource values never need a migration.
//

import Foundation
import SwiftData

@Model
final class ZoneEvent {
    @Attribute(.unique) var id: UUID
    var visitId: UUID
    var zoneId: UUID
    var activityTypeRaw: String
    var startTime: Date
    var endTime: Date?
    /// 0...1. Below `ActivityGuess.confirmationThreshold` the UI asks for a one-tap confirm.
    var confidence: Double
    var sourceRaw: String
    /// Optional private note about this recorded activity segment.
    var note: String?

    init(id: UUID = UUID(), visitId: UUID, zoneId: UUID, activity: ActivityType,
         start: Date = .now, end: Date? = nil, confidence: Double, source: ZoneEventSource) {
        self.id = id
        self.visitId = visitId
        self.zoneId = zoneId
        self.activityTypeRaw = activity.rawValue
        self.startTime = start
        self.endTime = end
        self.confidence = min(max(confidence, 0), 1)
        self.sourceRaw = source.rawValue
        self.note = nil
    }

    var activityType: ActivityType {
        get { ActivityType(raw: activityTypeRaw) }
        set { activityTypeRaw = newValue.rawValue }
    }

    var source: ZoneEventSource {
        get { ZoneEventSource(rawValue: sourceRaw) ?? .inferred }
        set { sourceRaw = newValue.rawValue }
    }

    var duration: TimeInterval? { DurationMath.duration(checkIn: startTime, checkOut: endTime) }

    var snapshot: ZoneEventSnapshot {
        ZoneEventSnapshot(id: id, visitId: visitId, zoneId: zoneId,
                          activityTypeRaw: activityTypeRaw, startTime: startTime,
                          endTime: endTime, confidence: confidence, sourceRaw: sourceRaw)
    }
}
