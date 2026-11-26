//
//  ActivityType.swift
//  GymTracker
//
//  Pure Swift (Foundation only) — compiles on iOS and Linux.
//
//  Extensible raw-string enum. Persisted as its String raw value, so adding
//  new cases never requires a SwiftData migration. Unknown strings decode to
//  `.other` instead of failing.
//

import Foundation

enum ActivityType: String, Codable, CaseIterable, Sendable {
    case inclineWalk = "incline_walk"
    case farmerWalk  = "farmer_walk"
    case cycling
    case weights
    case other

    /// Lenient initializer: never fails, unknown raw values map to `.other`.
    init(raw: String) {
        self = ActivityType(rawValue: raw) ?? .other
    }

    /// Lenient decoding so a future build's new raw value doesn't crash an older build.
    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = ActivityType(raw: raw)
    }

    var displayName: String {
        switch self {
        case .inclineWalk: return "Incline walk"
        case .farmerWalk:  return "Farmer walk"   // farmer vs suitcase carry is intentionally NOT distinguished
        case .cycling:     return "Cycling"
        case .weights:     return "Weights"
        case .other:       return "Other"
        }
    }

    /// Broad category CoreMotion can realistically detect (spec §2.5).
    var broadCategory: BroadCategory {
        switch self {
        case .inclineWalk, .farmerWalk: return .walking
        case .cycling:                  return .cardio
        case .weights:                  return .lifting
        case .other:                    return .unknown
        }
    }

    enum BroadCategory: String, Codable, Sendable {
        case cardio, lifting, walking, unknown
    }
}

/// Where a ZoneEvent's activity label came from.
enum ZoneEventSource: String, Codable, CaseIterable, Sendable {
    case inferred   // CoreMotion / beacon guess
    case confirmed  // user tapped confirm/correct
    case voice      // "started farmer walks"
}
