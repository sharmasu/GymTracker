//
//  LocationService.swift
//  GymTracker
//
//  Seam: geofence entry/exit + debug-only compass heading.
//
//  Layout of this file:
//    1. Pure Swift (Linux-testable): LocationAuthState, HeadingSample,
//       GeofenceSpec, the LocationService protocol, MockLocationService.
//    2. Apple-only: CoreLocationService (CLLocationManager wrapper),
//       compiled only when CoreLocation is available.
//
//  The heading is a DEBUG confidence signal only. It is never used to decide
//  check-in / check-out (indoor metal and concrete wreck compass accuracy).
//

import Foundation

// MARK: - Pure core

enum AutoCheckInPreference {
    /// A missing preference means automatic check-in is on; a saved choice wins.
    static func isEnabled(storedValue: Bool?) -> Bool { storedValue ?? true }
}

/// App-level view of location authorization (maps 1:1 to the five cases the
/// permission gate handles).
enum LocationAuthState: String, CaseIterable, Sendable {
    case notDetermined
    case whileUsing
    case denied
    case restricted
    case authorizedAlways

    /// Automatic geofence check-out requires Always.
    var allowsBackgroundGeofencing: Bool { self == .authorizedAlways }

    /// The app is still usable (manual check-in/out) in every state except
    /// notDetermined, where we first show the explainer.
    var canUseManualMode: Bool { self != .notDetermined }
}

struct HeadingSample: Equatable, Sendable {
    var degrees: Double      // magnetic/true heading 0..<360
    var accuracy: Double     // degrees; negative = invalid
    var timestamp: Date
}

/// Framework-free description of the circular geofence.
struct GeofenceSpec: Equatable, Sendable {
    var identifier: String
    var latitude: Double
    var longitude: Double
    var radiusMeters: Double

    static let allowedRadius: ClosedRange<Double> = 50...80

    init(identifier: String, latitude: Double, longitude: Double, radiusMeters: Double) {
        self.identifier = identifier
        self.latitude = latitude
        self.longitude = longitude
        self.radiusMeters = min(max(radiusMeters, Self.allowedRadius.lowerBound),
                                Self.allowedRadius.upperBound)
    }
}

enum GymBoundaryState: Sendable {
    case unknown
    case inside
    case outside
}

struct LocationFix: Equatable, Sendable {
    var latitude: Double
    var longitude: Double
    var horizontalAccuracy: Double
    var timestamp: Date
}

enum GymPinCalibration {
    enum Rejection: String, Equatable {
        case invalid
        case stale
        case inaccurate
        case tooFar
    }

    static func rejection(for fix: LocationFix, gym: GeofenceSpec, now: Date) -> Rejection? {
        guard (-90...90).contains(fix.latitude), (-180...180).contains(fix.longitude),
              fix.latitude.isFinite, fix.longitude.isFinite else { return .invalid }
        guard (0...30).contains(now.timeIntervalSince(fix.timestamp)) else { return .stale }
        guard fix.horizontalAccuracy > 0, fix.horizontalAccuracy <= 50 else { return .inaccurate }
        let latitudeDistance = (fix.latitude - gym.latitude) * .pi / 180
        let longitudeDistance = (fix.longitude - gym.longitude) * .pi / 180
        let latitudeA = gym.latitude * .pi / 180
        let latitudeB = fix.latitude * .pi / 180
        let a = pow(sin(latitudeDistance / 2), 2)
              + cos(latitudeA) * cos(latitudeB) * pow(sin(longitudeDistance / 2), 2)
        let distance = 6_371_000 * 2 * atan2(sqrt(a), sqrt(max(0, 1 - a)))
        return distance <= 250 ? nil : .tooFar
    }
}

protocol LocationService: AnyObject {
    var onRegionEvent: ((RegionEvent) -> Void)? { get set }
    var onRegionState: ((Bool) -> Void)? { get set }
    /// Debug only — logged, never decides anything.
    var onHeading: ((HeadingSample) -> Void)? { get set }
    var onAuthorizationChange: ((LocationAuthState) -> Void)? { get set }

    var authState: LocationAuthState { get }

    func requestWhenInUse()
    func requestAlways()
    /// Re-reads the system authorization (called when the app returns to foreground).
    func refreshAuthorization()

    func startMonitoring(_ geofence: GeofenceSpec)
    func refreshRegionState()
    func requestCurrentLocation(_ completion: @escaping (LocationFix?) -> Void)
    func stopMonitoring()
}

/// Test double: drive region / heading / auth events by hand.
final class MockLocationService: LocationService {
    var onRegionEvent: ((RegionEvent) -> Void)?
    var onRegionState: ((Bool) -> Void)?
    var onHeading: ((HeadingSample) -> Void)?
    var onAuthorizationChange: ((LocationAuthState) -> Void)?

    private(set) var authState: LocationAuthState
    private(set) var monitored: GeofenceSpec?
    private(set) var requestWhenInUseCount = 0
    private(set) var requestAlwaysCount = 0
    private(set) var refreshCount = 0
    var nextLocationFix: LocationFix?

    init(authState: LocationAuthState = .authorizedAlways) {
        self.authState = authState
    }

    func requestWhenInUse() { requestWhenInUseCount += 1 }
    func requestAlways() { requestAlwaysCount += 1 }
    func refreshAuthorization() { refreshCount += 1; onAuthorizationChange?(authState) }
    func startMonitoring(_ geofence: GeofenceSpec) { monitored = geofence }
    func refreshRegionState() {}
    func requestCurrentLocation(_ completion: @escaping (LocationFix?) -> Void) {
        completion(nextLocationFix)
    }
    func stopMonitoring() { monitored = nil }

    // Simulation helpers
    func simulate(_ event: RegionEvent) { onRegionEvent?(event) }
    func simulateRegionState(inside: Bool) { onRegionState?(inside) }
    func simulateHeading(_ degrees: Double, accuracy: Double, at date: Date = Date()) {
        onHeading?(HeadingSample(degrees: degrees, accuracy: accuracy, timestamp: date))
    }
    func simulateAuthorization(_ state: LocationAuthState) {
        authState = state
        onAuthorizationChange?(state)
    }
}

// MARK: - Apple implementation

#if (canImport(CoreLocation) || GT_FORCE_APPLE) && !GT_PURE_TESTS
import CoreLocation
import OSLog

private enum RegionMonitorLog {
    static let logger = Logger(subsystem: "GymTracker", category: "RegionMonitor")
}

extension LocationAuthState {
    init(_ status: CLAuthorizationStatus) {
        switch status {
        case .notDetermined:        self = .notDetermined
        case .restricted:           self = .restricted
        case .denied:               self = .denied
        case .authorizedWhenInUse:  self = .whileUsing
        case .authorizedAlways:     self = .authorizedAlways
        @unknown default:           self = .denied
        }
    }
}

/// CLLocationManager wrapper: circular region monitoring + heading.
///
/// Uses classic region monitoring (works without the `location` background
/// mode; iOS relaunches the app for region events). iOS throttles these, so a
/// 5–10 min lag on exit is expected and acceptable for analytics.
/// Note: Xcode 15+ may flag `CLCircularRegion` / `startMonitoring(for:)` as
/// deprecated in favour of `CLMonitor`; they still work on iOS 17/18.
final class CoreLocationService: NSObject, LocationService, CLLocationManagerDelegate {
    var onRegionEvent: ((RegionEvent) -> Void)?
    var onRegionState: ((Bool) -> Void)?
    var onHeading: ((HeadingSample) -> Void)?
    var onAuthorizationChange: ((LocationAuthState) -> Void)?

    private let manager = CLLocationManager()
    private var currentRegion: CLCircularRegion?
    private var currentLocationCompletion: ((LocationFix?) -> Void)?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        manager.headingFilter = 10
    }

    var authState: LocationAuthState { LocationAuthState(manager.authorizationStatus) }

    func requestWhenInUse() { manager.requestWhenInUseAuthorization() }
    func requestAlways() { manager.requestAlwaysAuthorization() }
    func refreshAuthorization() { onAuthorizationChange?(authState) }

    func startMonitoring(_ geofence: GeofenceSpec) {
        stopMonitoring()
        guard CLLocationManager.isMonitoringAvailable(for: CLCircularRegion.self) else {
            RegionMonitorLog.logger.error("monitoring_unavailable")
            return
        }
        let center = CLLocationCoordinate2D(latitude: geofence.latitude, longitude: geofence.longitude)
        let radius = min(geofence.radiusMeters, manager.maximumRegionMonitoringDistance)
        let region = CLCircularRegion(center: center, radius: radius, identifier: geofence.identifier)
        region.notifyOnEntry = true
        region.notifyOnExit = true
        currentRegion = region
        manager.startMonitoring(for: region)
        RegionMonitorLog.logger.info("monitoring_started authorization=\(self.authState.rawValue, privacy: .public)")
        // Ask once for the current inside/outside state (helps phone-dies recovery).
        manager.requestState(for: region)
        if CLLocationManager.headingAvailable() { manager.startUpdatingHeading() }
    }

    func stopMonitoring() {
        for region in manager.monitoredRegions { manager.stopMonitoring(for: region) }
        manager.stopUpdatingHeading()
        currentRegion = nil
    }

    func refreshRegionState() {
        guard let currentRegion else { return }
        manager.requestState(for: currentRegion)
    }

    func requestCurrentLocation(_ completion: @escaping (LocationFix?) -> Void) {
        guard authState == .authorizedAlways || authState == .whileUsing else {
            completion(nil)
            return
        }
        currentLocationCompletion = completion
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.requestLocation()
    }

    // MARK: CLLocationManagerDelegate

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        RegionMonitorLog.logger.info("authorization_changed state=\(self.authState.rawValue, privacy: .public)")
        onAuthorizationChange?(authState)
    }

    func locationManager(_ manager: CLLocationManager, didEnterRegion region: CLRegion) {
        guard region.identifier == currentRegion?.identifier else { return }
        RegionMonitorLog.logger.info("entry_delivered")
        onRegionState?(true)
        onRegionEvent?(.entered)
    }

    func locationManager(_ manager: CLLocationManager, didExitRegion region: CLRegion) {
        guard region.identifier == currentRegion?.identifier else { return }
        RegionMonitorLog.logger.info("exit_delivered")
        onRegionState?(false)
        onRegionEvent?(.exited)
    }

    func locationManager(_ manager: CLLocationManager, didDetermineState state: CLRegionState,
                         for region: CLRegion) {
        // State requests confirm whether a delayed check-in may begin or finish.
        // A state report is distinct from a crossing event.
        guard region.identifier == currentRegion?.identifier else { return }
        RegionMonitorLog.logger.info("state_delivered raw=\(state.rawValue)")
        if state == .inside { onRegionState?(true) }
        if state == .outside { onRegionState?(false) }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        let degrees = newHeading.trueHeading >= 0 ? newHeading.trueHeading : newHeading.magneticHeading
        onHeading?(HeadingSample(degrees: degrees, accuracy: newHeading.headingAccuracy,
                                 timestamp: newHeading.timestamp))
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let completion = currentLocationCompletion else { return }
        currentLocationCompletion = nil
        guard let location = locations.last else { completion(nil); return }
        completion(LocationFix(latitude: location.coordinate.latitude,
                               longitude: location.coordinate.longitude,
                               horizontalAccuracy: location.horizontalAccuracy,
                               timestamp: location.timestamp))
    }

    func locationManager(_ manager: CLLocationManager, monitoringDidFailFor region: CLRegion?,
                         withError error: Error) {
        RegionMonitorLog.logger.error("monitoring_failed code=\((error as NSError).code)")
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        RegionMonitorLog.logger.error("location_failed code=\((error as NSError).code)")
        let completion = currentLocationCompletion
        currentLocationCompletion = nil
        completion?(nil)
    }
}

extension LocationService {
    /// Convenience bridging from the SwiftData model.
    func startMonitoring(gym: Gym) {
        startMonitoring(GeofenceSpec(identifier: gym.id.uuidString, latitude: gym.latitude,
                                     longitude: gym.longitude, radiusMeters: gym.radiusMeters))
    }
}
#endif
