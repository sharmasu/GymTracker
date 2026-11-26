//
//  Container.swift
//  GymTracker
//
//  SwiftData ModelContainer protected for background location writes after
//  the device's first unlock. Apple-only.
//  Zero network: nothing here (or anywhere in the MVP) talks to a server.
//

import Foundation
import SwiftData

enum Container {

    static let schema = Schema([
        Gym.self,
        Zone.self,
        Visit.self,
        ZoneEvent.self,
        AnalyticsEvent.self,
        MembershipCard.self,
    ])

    static var storeURL: URL {
        URL.applicationSupportDirectory.appending(path: "GymTracker.store")
    }

    /// Production container: on-disk and protected until the device's first unlock.
    static func make() throws -> ModelContainer {
        try FileManager.default.createDirectory(at: .applicationSupportDirectory,
                                                withIntermediateDirectories: true)
        // Upgrade existing protected stores before opening them. New SQLite
        // sidecars inherit this protection from the support directory.
        try applyBackgroundProtection()
        let config = ModelConfiguration(schema: schema, url: storeURL, allowsSave: true,
                                        cloudKitDatabase: .none)   // local-only
        let container = try ModelContainer(for: schema, configurations: [config])
        try applyBackgroundProtection()
        return container
    }

    /// In-memory container for previews and unit tests on device/simulator.
    static func makeInMemory() throws -> ModelContainer {
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        return try ModelContainer(for: schema, configurations: [config])
    }

    /// Keeps the database accessible to background location events after first unlock.
    static func applyBackgroundProtection() throws {
        let fm = FileManager.default
        let protection = FileProtectionType.completeUntilFirstUserAuthentication
        try fm.setAttributes([.protectionKey: protection],
                             ofItemAtPath: URL.applicationSupportDirectory.path(percentEncoded: false))
        for suffix in ["", "-wal", "-shm"] {
            let path = storeURL.path(percentEncoded: false) + suffix
            if fm.fileExists(atPath: path) {
                try fm.setAttributes([.protectionKey: protection], ofItemAtPath: path)
            }
        }
    }
}
