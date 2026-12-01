# Named Positions and Activity Suggestions Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [x]`) syntax for tracking.

**Goal:** Let a checked-in user identify a named gym position manually or by machine code, record timed activities there, and receive confirmed weekday-based suggestions.

**Architecture:** Reuse SwiftData `Zone` and `ZoneEvent`. Keep deterministic ranking and code normalization in a pure Swift service shared by the app and standalone suite. `AppState` owns persistence and the active segment; focused SwiftUI screens own setup and visit controls. The automatic mode offers history-based prompts while Home is open and never claims physical indoor detection.

**Tech Stack:** iOS 17, Swift 5, SwiftUI, SwiftData, VisionKit camera scanning, Foundation-only ranking core.

**Spec:** `GymTracker/GYM_TRACKER_MASTER.md` §2.13.

## Global Constraints

- Preserve iOS 17 and Swift 5 settings.
- Preserve saved visits, zones, and activity events; do not reset the app container.
- Keep data local; do not add third-party dependencies.
- Suggestions require confirmation and must not silently record exercise.
- Manual position choice stays available in every preferred mode.

## Review Focus

- Generic machine codes shared by two positions must lead to a choice, never an incorrect automatic selection.
- Retired positions remain resolvable for past events but do not appear in the normal picker.
- Events from older builds with generated zone IDs must not influence position suggestions.
- App relaunch during an open activity must restore and finish the segment safely.
- A failed save must not make the UI claim an activity started or ended.

---

### Task 1: Pure matching and suggestion rules

**Files:** Create `GymTracker/Services/PositionSuggestion.swift`; modify `Tests/main.swift`, `Tests/run_tests.sh`.

**Interfaces:** `PositionMatcher.matches(code:positions:) -> [PositionRecord]`; `PositionSuggester.activity(for:history:weekday:usualActivity:excludingVisitID:) -> ActivitySuggestion?`; `PositionSuggester.position(from:history:weekday:excludingVisitID:) -> PositionSuggestion?`.

- [x] Write failing standalone tests for code normalization/collisions, weekday ranking, usual-activity fallback, retired and legacy exclusion, deterministic ties, and weak-evidence suppression.
- [x] Run `Tests/run_tests.sh` and observe the expected missing-symbol failure.
- [x] Implement the smallest Foundation-only models and rules that satisfy the tests.
- [x] Run the standalone suite and confirm all cases pass.

### Task 2: Persist positions and activity segments

**Files:** Modify `GymTracker/Models/Zone.swift`, `GymTracker/State/AppState.swift`.

**Interfaces:** `AppState` exposes position CRUD, selected position, active segment, code lookup, activity suggestions, start/pause/finish, and an observed suggestion state. Persist successful operations with `ModelContext.save()` and roll back failures.

- [x] Add testable segment transition rules to the pure core, with failing tests for start, pause, resume, switch, check-out, and relaunch recovery.
- [x] Run the standalone suite and observe expected failures.
- [x] Extend `Zone` with optional code/usual activity/retired state using migration-compatible defaults; connect AppState to stable zone IDs and close active segments on visit check-out.
- [x] Run the standalone suite and Xcode code diagnostics; correct implementation errors.

### Task 3: Setup and scanner UI

**Files:** Create `GymTracker/Views/PositionsScreen.swift`, `GymTracker/Views/MachineCodeScanner.swift`; modify `GymTracker/Views/ConfigScreen.swift`; update camera usage description using Xcode AddInfoPlist.

**Interfaces:** Gym tab links to Positions & tracking; position list and editor support name, usual activity, scan/replace code, retire; preferred method and suggestion delay are app-level settings.

- [x] Add setup and scanner views using iOS 17-compatible APIs and explicit unsupported/denied fallback.
- [x] Verify with Xcode diagnostics and build.

### Task 4: Home activity flow

**Files:** Create `GymTracker/Views/CurrentActivityCard.swift`; modify `GymTracker/Views/HomeScreen.swift`, `GymTracker/State/AppState.swift`.

**Interfaces:** Home shows manual, scan, and suggestion options in that order; activity suggestion reason; Start/Change/Pause/Finish; elapsed timer and confirmed active segment.

- [x] Implement the checked-in flow without changing checked-out barcode behavior.
- [x] Verify with Xcode diagnostics and build; perform simulator UI check where available.

### Task 5: Verification and spec evidence

**Files:** Modify `GymTracker/GymTracker/GYM_TRACKER_MASTER.md` status and evidence.

- [x] Build with Xcode BuildProject.
- [x] Run all tests in the active Xcode test plan and record exact counts.
- [x] Run `Tests/run_tests.sh` and record exact counts.
- [x] Document simulator/device checks and update status to `Implemented in code; awaiting user confirmation` if implementation passes.
