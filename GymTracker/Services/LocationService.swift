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

    init(authState: LocationAuthState = .authorizedAlways) {
        self.authState = authState
    }

    func requestWhenInUse() { requestWhenInUseCount += 1 }
    func requestAlways() { requestAlwaysCount += 1 }
    func refreshAuthorization() { refreshCount += 1; onAuthorizationChange?(authState) }
    func startMonitoring(_ geofence: GeofenceSpec) { monitored = geofence }
    func refreshRegionState() {}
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
        guard CLLocationManager.isMonitoringAvailable(for: CLCircularRegion.self) else { return }
        let center = CLLocationCoordinate2D(latitude: geofence.latitude, longitude: geofence.longitude)
        let radius = min(geofence.radiusMeters, manager.maximumRegionMonitoringDistance)
        let region = CLCircularRegion(center: center, radius: radius, identifier: geofence.identifier)
        region.notifyOnEntry = true
        region.notifyOnExit = true
        currentRegion = region
        manager.startMonitoring(for: region)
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

    // MARK: CLLocationManagerDelegate

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        onAuthorizationChange?(authState)
    }

    func locationManager(_ manager: CLLocationManager, didEnterRegion region: CLRegion) {
        guard region.identifier == currentRegion?.identifier else { return }
        onRegionState?(true)
        onRegionEvent?(.entered)
    }

    func locationManager(_ manager: CLLocationManager, didExitRegion region: CLRegion) {
        guard region.identifier == currentRegion?.identifier else { return }
        onRegionState?(false)
        onRegionEvent?(.exited)
    }

    func locationManager(_ manager: CLLocationManager, didDetermineState state: CLRegionState,
                         for region: CLRegion) {
        // State requests confirm whether a delayed check-in may begin or finish.
        // A state report is distinct from a crossing event.
        guard region.identifier == currentRegion?.identifier else { return }
        if state == .inside { onRegionState?(true) }
        if state == .outside { onRegionState?(false) }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        let degrees = newHeading.trueHeading >= 0 ? newHeading.trueHeading : newHeading.magneticHeading
        onHeading?(HeadingSample(degrees: degrees, accuracy: newHeading.headingAccuracy,
                                 timestamp: newHeading.timestamp))
    }

    func locationManager(_ manager: CLLocationManager, monitoringDidFailFor region: CLRegion?,
                         withError error: Error) {
        // Surfaced via analytics by AppState if needed; keep silent here.
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}

extension LocationService {
    /// Convenience bridging from the SwiftData model.
    func startMonitoring(gym: Gym) {
        startMonitoring(GeofenceSpec(identifier: gym.id.uuidString, latitude: gym.latitude,
                                     longitude: gym.longitude, radiusMeters: gym.radiusMeters))
    }
}
#endif
