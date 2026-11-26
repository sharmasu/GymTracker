//
//  ActivityInferenceService.swift
//  GymTracker
//
//  Seam: broad activity category (cardio / lifting / walking) from CoreMotion.
//  Future: beacons / Wi-Fi / on-device ML for zone-level (3–5 m) detail.
//
//  Farmer walk vs suitcase carry is intentionally NOT attempted (unsolved).
//
//  Layout: pure core (ActivityGuess, ActivityClassifier, protocol, test
//  double) first; the CoreMotion implementation is Apple-only.
//

import Foundation

// MARK: - Pure core

struct ActivityGuess: Equatable, Sendable {
    var activity: ActivityType
    var confidence: Double      // 0...1

    /// Below this, the UI shows a one-tap confirm/correct prompt.
    static let confirmationThreshold = 0.6

    var needsConfirmation: Bool { confidence < Self.confirmationThreshold }

    static let unknown = ActivityGuess(activity: .other, confidence: 0)
}

/// Framework-free mirror of CMMotionActivity's flags.
struct MotionSample: Equatable, Sendable {
    enum Confidence: Int, Sendable { case low = 0, medium = 1, high = 2 }
    var stationary = false
    var walking = false
    var running = false
    var cycling = false
    var automotive = false
    var confidence: Confidence = .low
}

enum ActivityClassifier {
    static func baseConfidence(_ c: MotionSample.Confidence) -> Double {
        switch c {
        case .low: return 0.3
        case .medium: return 0.6
        case .high: return 0.9
        }
    }

    /// Maps a motion sample to the best *broad* guess. Walking is reported as
    /// incline walk but capped below the confirmation threshold because it may
    /// equally be a carry — the user confirms with one tap.
    static func classify(_ s: MotionSample) -> ActivityGuess {
        let base = baseConfidence(s.confidence)
        if s.automotive { return .unknown }                         // not in the gym
        if s.cycling { return ActivityGuess(activity: .cycling, confidence: base) }
        if s.running { return ActivityGuess(activity: .other, confidence: base * 0.8) } // treadmill run
        if s.walking { return ActivityGuess(activity: .inclineWalk, confidence: min(base, 0.5)) }
        if s.stationary { return ActivityGuess(activity: .weights, confidence: base * 0.7) }
        return .unknown
    }
}

protocol ActivityInferenceService: AnyObject {
    func currentGuess() async -> ActivityGuess
}

/// Test double: returns a scripted sequence of guesses (last one repeats).
final class FixedActivityInference: ActivityInferenceService {
    private var script: [ActivityGuess]
    private(set) var callCount = 0

    init(_ script: [ActivityGuess] = [.unknown]) {
        self.script = script.isEmpty ? [.unknown] : script
    }

    func currentGuess() async -> ActivityGuess {
        defer { callCount += 1 }
        return script[min(callCount, script.count - 1)]
    }
}

// MARK: - Apple implementation

#if (canImport(CoreMotion) || GT_FORCE_APPLE) && !GT_PURE_TESTS
import CoreMotion

extension MotionSample {
    init(_ a: CMMotionActivity) {
        self.init(stationary: a.stationary, walking: a.walking, running: a.running,
                  cycling: a.cycling, automotive: a.automotive,
                  confidence: Confidence(rawValue: a.confidence.rawValue) ?? .low)
    }
}

/// CoreMotion-backed inference. Requires NSMotionUsageDescription.
final class CoreMotionActivityInference: ActivityInferenceService {
    private let manager = CMMotionActivityManager()
    private let queue = OperationQueue()

    var isAvailable: Bool { CMMotionActivityManager.isActivityAvailable() }

    /// Looks at the last 2 minutes of activity and classifies the most recent sample.
    func currentGuess() async -> ActivityGuess {
        guard isAvailable else { return .unknown }
        let end = Date()
        let start = end.addingTimeInterval(-120)
        return await withCheckedContinuation { continuation in
            manager.queryActivityStarting(from: start, to: end, to: queue) { activities, _ in
                guard let last = activities?.last else {
                    continuation.resume(returning: .unknown)
                    return
                }
                continuation.resume(returning: ActivityClassifier.classify(MotionSample(last)))
            }
        }
    }
}
#endif
