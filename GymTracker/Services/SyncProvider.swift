//
//  SyncProvider.swift
//  GymTracker
//
//  Seam: future cloud sync. MVP ships the no-op, so the app makes ZERO
//  network calls. Swapping in a real backend = one new conforming type;
//  AppState and the views don't change.
//
//  Pure Swift — compiles on iOS and Linux.
//

import Foundation

protocol SyncProvider: AnyObject {
    func push() async throws
    func pull() async throws
}

/// MVP implementation: does nothing, never touches the network.
final class NoOpSyncProvider: SyncProvider {
    init() {}
    func push() async throws {}
    func pull() async throws {}
}

/// Test double: counts calls and can be told to fail.
final class RecordingSyncProvider: SyncProvider {
    struct SimulatedFailure: Error {}

    private(set) var pushCount = 0
    private(set) var pullCount = 0
    var shouldFail = false

    func push() async throws {
        pushCount += 1
        if shouldFail { throw SimulatedFailure() }
    }

    func pull() async throws {
        pullCount += 1
        if shouldFail { throw SimulatedFailure() }
    }
}
