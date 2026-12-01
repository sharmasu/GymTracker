# Background Learn Evidence, FTMS, and NFC Implementation Plan

> **For agentic workers:** Use superpowers:executing-plans task by task. This plan is for the existing shared workspace; preserve its uncommitted user work.

**Goal:** Continue opt-in Learn Mode across lock/background, show trustworthy collected path evidence, and let users identify/link machines via FTMS BLE discovery or NFC tap.

**Architecture:** Core Location callbacks and Core Motion steps feed the existing local Learn session store; no periodic copy of a stale fix. A MapKit report draws only accurate fixes without bridging long gaps. Core Bluetooth scans for FTMS service `1826`; Core NFC reads NDEF only on user action. Device identifiers link through a separate local association file keyed by stable position ID.

**Tech Stack:** iOS 17, Swift 5, SwiftUI, MapKit, CoreLocation, CoreMotion, CoreBluetooth, CoreNFC, SwiftData, Foundation JSON.

**Spec:** `docs/superpowers/specs/2026-11-30-background-learn-map-ftms-design.md`.

## Global Constraints

- Preserve saved visits, positions, and old Learn sessions. No app-container reset.
- Use Apple frameworks only. Never log coordinates, BLE identifiers, or NFC payloads.
- Keep diagnostic logs until explicit user acceptance.
- Real background behavior and physical BLE/NFC require an iPhone check.

## Task 1: Background Learn evidence

**Files:** `GymTracker/Models/LearnMode.swift`, `GymTracker/Services/LearnModeRecorder.swift`, `GymTracker/Views/RootView.swift`, `GymTracker/Views/LearnModeScreen.swift`, `GymTracker/Info.plist`, `Tests/main.swift`.

- [x] Add pure tests for walking inference from sparse step events, old-session decoding, and rejection of poor location fixes.
- [x] Remove periodic snapshot Task; persist each real Core Location callback and each cumulative pedometer update with actual timestamps.
- [x] Add the `location` background mode and set `allowsBackgroundLocationUpdates` only for an active opt-in session; retain session across scene inactive, stop on visit end/manual stop.
- [x] Recover unexpected termination as interrupted evidence; reconcile step total on stop/foreground return where possible.
- [x] Update UI copy and spec; run tests and simulator Xcode build.

## Task 2: Evidence map

**Files:** `GymTracker/Models/LearnMode.swift`, new `GymTracker/Views/LearnEvidenceMap.swift`, `GymTracker/Views/LearnModeScreen.swift`, `Tests/main.swift`.

- [x] Add tests for valid path segments, long gaps, and empty/poor-fix sessions.
- [x] Add MapKit path view with start/end markers and clear no-reliable-trail state; show actual fix times, quality, and gaps.
- [x] Link from Learn report and visit history; run tests and simulator build.

## Task 3: FTMS discovery and position linking

**Files:** new pure `GymTracker/Models/MachineAssociation.swift`, new `GymTracker/Services/FTMSScanner.swift`, new `GymTracker/Views/MachineDiscoveryScreen.swift`, `GymTracker/Views/ConfigScreen.swift`, `Tests/main.swift`, `Tests/run_tests.sh`, `GymTracker/Info.plist`.

- [x] Add tests for FTMS UUID classification, association persistence, and duplicate mapping handling.
- [x] Scan only advertised `1826` peripherals on explicit screen entry; verify `1826` service and supported data characteristic on user selection. Stop scan on exit.
- [x] Show discoverable list near Gym map; let user link a verified device to a named position, preserving stable position IDs. No workout control commands.
- [x] Add Bluetooth usage text and private diagnostic logs; run tests and simulator build.

## Task 4: NFC tap-to-identify

**Files:** new `GymTracker/Services/MachineNFCReader.swift`, `GymTracker/Views/MachineDiscoveryScreen.swift`, `GymTracker/Models/MachineAssociation.swift`, `GymTracker/Info.plist`, new `GymTracker/GymTracker.entitlements`, `GymTracker.xcodeproj/project.pbxproj`, `Tests/main.swift`.

- [x] Add tests for NDEF payload validation/normalization and duplicate association lookup.
- [x] Add explicit NFC NDEF scan with supported-device check; show payload before saving a link to a named position. No automatic activity recording.
- [x] Add NFC usage text and entitlement file; keep NFC disabled in the Personal Team build and document the entitlement plus `NFC_ENABLED` activation for a supported team.

## Final verification

- [x] Simulator Xcode build; active Xcode test plan (0 tests); `Tests/run_tests.sh` (100 passed, 0 failed); `git diff --check`.
- [x] Check simulator navigation/empty states where supported. Document physical iPhone checks still needed for locked background tracking, real FTMS and NFC tags.
- [x] Mark spec `Implemented in code; awaiting user confirmation`, keep feature diagnostics.
