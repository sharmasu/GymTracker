import Foundation

protocol DrivingEvidenceService: AnyObject {
    func wasDriving(from start: Date, to end: Date) async -> Bool
}

enum DrivingEvidence {
    static func qualifies(_ sample: MotionSample) -> Bool {
        sample.automotive && sample.confidence == .high
    }
}

#if canImport(CoreMotion) && !GT_PURE_TESTS
import CoreMotion
import OSLog

private enum DrivingEvidenceLog {
    static let logger = Logger(subsystem: "GymTracker", category: "DrivingEvidence")
}

/// Historical motion evidence works when a geofence wakes the app after driving began.
final class CoreMotionDrivingEvidence: DrivingEvidenceService {
    private let manager = CMMotionActivityManager()
    private let queue = OperationQueue()

    func wasDriving(from start: Date, to end: Date) async -> Bool {
        guard CMMotionActivityManager.isActivityAvailable(), end >= start else {
            DrivingEvidenceLog.logger.info("motion_unavailable")
            return false
        }
        return await withCheckedContinuation { continuation in
            manager.queryActivityStarting(from: start, to: end, to: queue) { activities, error in
                if let error {
                    DrivingEvidenceLog.logger.error("motion_query_failed code=\((error as NSError).code)")
                }
                let driving = activities?.contains { DrivingEvidence.qualifies(MotionSample($0)) } ?? false
                continuation.resume(returning: driving)
            }
        }
    }
}
#endif
