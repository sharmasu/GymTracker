# Five-minute Visit Boundaries Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Five-minute automatic check-in and check-out with an outside-plus-driving early check-out.

**Architecture:** Persist pending region times and reconcile them after region callbacks and foreground return. Query Core Motion for recent high-confidence automotive activity only after outside evidence. Keep the visit state machine as the sole mutator.

**Tech Stack:** iOS 17, Swift 5, Core Location, Core Motion, SwiftUI, SwiftData, Swift Testing-style standalone suite.

**Spec:** `docs/superpowers/specs/2026-11-30-five-minute-visit-boundaries-design.md`

## Global Constraints

- Preserve saved visits and gym data; never reset the app container.
- Avoid third-party dependencies and force unwraps.
- Keep diagnostics until user confirms physical behavior.

## Review Focus

- Duplicate region events must not restart a pending timer.
- A return inside must cancel pending check-out.
- Driving while still inside must never close a visit.
- Process restart must retain pending state for the matching visit.
- A delayed callback must not create duplicate visits or close a newer visit.

## Task 1: Pure boundary state and tests

**Files:** `GymTracker/State/AppState.swift`, `Tests/main.swift`.

- [x] Write failing five-minute entry/exit, cancellation, duplicate, and driving-gate tests.
- [x] Set entry interval to five minutes and add a pure pending exit model keyed by visit ID.
- [x] Run `Tests/run_tests.sh` and verify the new tests pass.

## Task 2: Region and motion integration

**Files:** `GymTracker/State/AppState.swift`, `GymTracker/Services/LocationService.swift`, `GymTracker/Services/DrivingEvidenceService.swift`, `GymTracker/Views/ConfigScreen.swift`, `Tests/run_tests.sh`.

- [x] Add safe Core Motion historical automotive query and inject a testable service.
- [x] Start/reconcile persisted pending entry and exit on region callbacks and foreground refresh; close early only on outside plus driving.
- [x] Add private diagnostic logs for event delivery, permission, timer, motion, and persistence failure.
- [x] Update UI copy from ten to five minutes.

## Task 3: Verification and spec

**Files:** `GymTracker/GYM_TRACKER_MASTER.md`, this plan.

- [x] Update current behavior and mark `Implemented in code; awaiting user confirmation`.
- [x] Build in Xcode, run active test plan and `Tests/run_tests.sh`, then check `git diff --check`.
- [x] Document that physical background timing and driving checks remain unverified.
