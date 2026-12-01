import Foundation
import CoreLocation
import CoreMotion
import Observation
import OSLog

enum LearnModeLog {
    static let logger = Logger(subsystem: "GymTracker", category: "LearnMode")
}

@MainActor
@Observable
final class LearnModeRecorder {
    private(set) var sessions: [LearnSession] = []
    private(set) var activeSessionID: UUID?
    var storageError: String?
    private(set) var locationStatus: String?

    @ObservationIgnored private let store = LearnSessionStore(url: LearnSessionStore.defaultURL)
    @ObservationIgnored private let locationSource = LearnLocationSource()
    @ObservationIgnored private let pedometer = CMPedometer()

    init() {
        do {
            sessions = try store.load()
            for index in sessions.indices where sessions[index].endedAt == nil {
                sessions[index].endedAt = sessions[index].samples.map(\.time).max() ?? sessions[index].startedAt
                sessions[index].wasInterrupted = true
            }
            try store.save(sessions)
            LearnModeLog.logger.info("sessions_loaded count=\(self.sessions.count)")
        } catch {
            storageError = "Learn Mode data could not be read. Existing data was not changed."
            LearnModeLog.logger.error("sessions_load_failed")
        }
    }

    var activeSession: LearnSession? {
        sessions.first { $0.id == activeSessionID }
    }

    func sessions(for visitID: UUID) -> [LearnSession] {
        sessions.filter { $0.visitID == visitID }
    }

    /// Save re-linked reports before deleting their old visit records.
    func reassignSessions(from sourceIDs: Set<UUID>, to targetID: UUID) throws -> [LearnSession] {
        guard activeSessionID == nil else { throw VisitMergeError.learnModeActive }
        let previous = sessions
        let updated = LearnSessionMerge.reassign(previous, from: sourceIDs, to: targetID)
        if updated != previous {
            try store.save(updated)
            sessions = updated
        }
        return previous
    }

    func restoreSessions(_ previous: [LearnSession]) throws {
        try store.save(previous)
        sessions = previous
    }

    func start(visitID: UUID, positionID: UUID?) {
        guard activeSessionID == nil, storageError == nil else { return }
        let session = LearnSession(visitID: visitID, startedAt: .now, positionID: positionID)
        sessions.append(session)
        activeSessionID = session.id
        save()
        guard activeSessionID != nil else { return }
        locationSource.onLocation = { [weak self] location in
            self?.recordLocation(location)
        }
        let locationStarted = locationSource.start()
        locationStatus = locationStarted ? nil : "Location access is unavailable. Learn Mode can still collect steps, but cannot draw a path."
        if CMPedometer.isStepCountingAvailable() {
            pedometer.startUpdates(from: session.startedAt) { [weak self] data, error in
                let steps = data?.numberOfSteps.intValue
                Task { @MainActor [weak self] in
                    if let steps { self?.recordSteps(steps, at: data?.endDate ?? .now) }
                    if error != nil { LearnModeLog.logger.error("pedometer_update_failed") }
                }
            }
            LearnModeLog.logger.info("pedometer_started")
        } else {
            LearnModeLog.logger.info("pedometer_unavailable")
        }
        LearnModeLog.logger.info("session_started location_authorized=\(locationStarted)")
    }

    func stop(reason: String, persist: Bool = true) {
        guard let id = activeSessionID else { return }
        locationSource.stop()
        pedometer.stopUpdates()
        if let index = sessions.firstIndex(where: { $0.id == id }) {
            sessions[index].endedAt = .now
        }
        activeSessionID = nil
        if persist { save() }
        if persist, let session = sessions.first(where: { $0.id == id }),
           CMPedometer.isStepCountingAvailable() {
            refreshSteps(for: id, from: session.startedAt, to: session.endedAt ?? .now)
        }
        LearnModeLog.logger.info("session_stopped reason=\(reason, privacy: .public)")
    }

    func refreshActiveSteps() {
        guard let id = activeSessionID,
              let session = sessions.first(where: { $0.id == id }),
              CMPedometer.isStepCountingAvailable() else { return }
        refreshSteps(for: id, from: session.startedAt, to: .now)
    }

    private func refreshSteps(for id: UUID, from start: Date, to end: Date) {
        pedometer.queryPedometerData(from: start, to: end) { [weak self] data, error in
            Task { @MainActor [weak self] in
                if let data {
                    self?.recordSteps(data.numberOfSteps.intValue, at: data.endDate, sessionID: id)
                    LearnModeLog.logger.info("steps_reconciled")
                } else if error != nil {
                    LearnModeLog.logger.error("steps_reconciliation_failed")
                }
            }
        }
    }

    private func recordLocation(_ location: CLLocation) {
        guard let activeSession,
              location.timestamp >= activeSession.startedAt else {
            LearnModeLog.logger.info("location_fix_ignored reason=before_session")
            return
        }
        append(LearnSample(time: location.timestamp, steps: nil,
                           latitude: location.coordinate.latitude,
                           longitude: location.coordinate.longitude,
                           horizontalAccuracy: location.horizontalAccuracy,
                           locationAgeSeconds: 0))
    }

    private func recordSteps(_ steps: Int, at time: Date, sessionID: UUID? = nil) {
        append(LearnSample(time: time, steps: steps, latitude: nil, longitude: nil,
                           horizontalAccuracy: nil, locationAgeSeconds: nil), sessionID: sessionID)
    }

    private func append(_ sample: LearnSample, sessionID: UUID? = nil) {
        guard let id = sessionID ?? activeSessionID,
              let index = sessions.firstIndex(where: { $0.id == id }) else { return }
        guard sessionID == nil || sample.time <= (sessions[index].endedAt ?? .distantFuture) else { return }
        if let steps = sample.steps,
           sessions[index].samples.last(where: { $0.steps != nil })?.steps == steps { return }
        sessions[index].samples.append(sample)
        let sampleCount = sessions[index].samples.count
        save()
        if sampleCount == 1 || sampleCount.isMultiple(of: 20) {
            let usable = LearningAnalyzer.usableLocationCount([sample]) == 1
            LearnModeLog.logger.info("evidence_captured count=\(sampleCount) location_usable=\(usable) steps_available=\(sample.steps != nil)")
        }
    }

    private func save() {
        do {
            try store.save(sessions)
            LearnModeLog.logger.info("sessions_saved")
        } catch {
            storageError = "Learn Mode samples could not be saved. Stop Learn Mode and free storage before trying again."
            LearnModeLog.logger.error("sessions_save_failed")
            stop(reason: "save_failed", persist: false)
        }
    }
}

@MainActor
private final class LearnLocationSource: NSObject, @preconcurrency CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    var onLocation: ((CLLocation) -> Void)?
    private var lastFixWasUsable: Bool?

    var isAuthorized: Bool {
        switch manager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse: return true
        default: return false
        }
    }

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = kCLDistanceFilterNone
        manager.pausesLocationUpdatesAutomatically = false
        manager.activityType = .fitness
    }

    func start() -> Bool {
        lastFixWasUsable = nil
        guard isAuthorized else {
            LearnModeLog.logger.info("location_unavailable reason=authorization")
            return false
        }
        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = true
        manager.startUpdatingLocation()
        LearnModeLog.logger.info("location_updates_started")
        return true
    }

    func stop() {
        manager.stopUpdatingLocation()
        manager.allowsBackgroundLocationUpdates = false
        onLocation = nil
        LearnModeLog.logger.info("location_updates_stopped")
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        for location in locations {
            let usable = location.horizontalAccuracy > 0 && location.horizontalAccuracy <= 10
            if lastFixWasUsable != usable {
                lastFixWasUsable = usable
                LearnModeLog.logger.info("location_quality_changed usable=\(usable)")
            }
            onLocation?(location)
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        LearnModeLog.logger.error("location_update_failed")
    }
}
