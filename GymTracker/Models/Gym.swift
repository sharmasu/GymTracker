//
//  Gym.swift
//  GymTracker
//
//  SwiftData model (iOS 17+). Apple-only.
//

import Foundation
import SwiftData
import CoreLocation

@Model
final class Gym {
    @Attribute(.unique) var id: UUID
    var name: String
    var latitude: Double
    var longitude: Double
    /// Geofence radius. Spec recommends 50–80 m.
    var radiusMeters: Double

    init(id: UUID = UUID(), name: String, latitude: Double, longitude: Double,
         radiusMeters: Double = Gym.defaultRadius) {
        self.id = id
        self.name = name
        self.latitude = latitude
        self.longitude = longitude
        self.radiusMeters = Gym.clampRadius(radiusMeters)
    }

    static let minRadius: Double = 50
    static let maxRadius: Double = 80
    static let defaultRadius: Double = 65

    static func clampRadius(_ r: Double) -> Double { min(max(r, minRadius), maxRadius) }

    var coordinate: CLLocationCoordinate2D {
        get { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
        set { latitude = newValue.latitude; longitude = newValue.longitude }
    }

    /// Region used by LocationService. Identifier = gym id so events map back.
    var region: CLCircularRegion {
        let r = CLCircularRegion(center: coordinate, radius: radiusMeters, identifier: id.uuidString)
        r.notifyOnEntry = true
        r.notifyOnExit = true
        return r
    }
}
