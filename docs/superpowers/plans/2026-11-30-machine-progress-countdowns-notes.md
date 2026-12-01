# Machine Progress, Visit Countdowns, and Notes Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Give visible progress and countdown feedback and persist visit and activity notes.

**Architecture:** FTMS scanner exposes per-machine verification state, and local link save runs away from the UI actor. AppState exposes both pending deadlines and note-save methods; existing SwiftData models gain optional fields. SwiftUI presents live countdowns and note editors.

**Tech Stack:** SwiftUI, SwiftData, CoreBluetooth, Swift concurrency, standalone pure-core tests.

**Spec:** `docs/superpowers/specs/2026-11-30-machine-progress-countdowns-notes-design.md`

## Global Constraints

- iOS 17 and current Swift language mode; no third-party dependency or `.pbxproj` edit.
- Preserve on-device data and report save errors.
- Keep diagnostic logs until user acceptance.

## Review Focus

- Bluetooth never answers: verification times out and retry is available.
- Duplicate link: saving remains idempotent and reports success.
- Re-entry cancels an outside countdown; manual check-out removes it.
- Old visits have no notes and still open after the schema change.
- A note save failure does not falsely display success.

### Task 1: FTMS and link feedback

- [x] Expose verifying machine ID, fail/disconnect/timeout completion in `FTMSScanner.swift`.
- [x] Add per-machine spinner, save spinner, and success/error state in `MachineDiscoveryScreen.swift`.
- [x] Verify via Xcode build and simulator UI; physical FTMS remains a device check.

### Task 2: Visit countdowns

- [x] Expose pending check-out deadline from `AppState.swift` and clear it on cancellation/closure.
- [x] Replace the check-in timestamp with a live countdown and add the check-out countdown in `HomeScreen.swift`.
- [x] Test countdown boundary logic in `Tests/main.swift` and run standalone suite.

### Task 3: Visit and activity notes

- [x] Add optional note fields to `Visit.swift` and `ZoneEvent.swift`.
- [x] Add explicit note-save methods in `AppState.swift` with logging and error propagation.
- [x] Add note editors to Home's visit/activity and `VisitHistoryScreen.swift`.
- [x] Build, run Xcode active test plan and standalone suite, and inspect simulator without deleting data.

### Task 4: Evidence and specification

- [x] Update `GYM_TRACKER_MASTER.md` with scope and exact validation results; label user acceptance pending.
