# Shake to Check In Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Let a person shake an iPhone to check in while the checked-out Home screen is visible.

**Architecture:** UIKit delivers a completed shake through a small responder hosted in Home. A pure gate decides whether the event may reach the existing `AppState.checkIn(source:)` method. The normal button remains available.

**Tech Stack:** iOS 17, Swift 5, SwiftUI, UIKit, existing Foundation-only standalone tests.

**Spec:** `GymTracker/GYM_TRACKER_MASTER.md` §2.11a.

## Global Constraints

- Do not modify saved visits or reset app data during verification.
- Do not check in from other tabs, sheets, or the background.
- Limit any Core Motion sampling to active checked-out Home and stop it when that screen is hidden.
- Do not change check-out behavior.

## Review Focus

- A shake during an open visit must not create a second visit.
- A shake outside the visible Home screen must not check in.
- A failed save must still surface the existing persistence error.
- Simulator checks cannot prove physical shake recognition.

### Device feedback follow-up (2026-11-29)

The user shook a physical iPhone while Check in was enabled; the UIKit-only responder did not check in. A direct Core Motion fallback now recognizes a quick alternating movement while the checked-out Home screen is visible. The UIKit event listener remains as a secondary path. The standalone suite includes deliberate-shake and single-jolt cases. Physical detection still requires the user's acceptance check.

---

### Task 1: Gate and source

**Files:** `GymTracker/Models/VisitState.swift`, `Tests/main.swift`.

- [x] Write a failing standalone test for foreground visible checked-out eligibility and rejection of checked-in, hidden, or inactive states.
- [x] Run `Tests/run_tests.sh` and observe the expected failure.
- [x] Implement the pure gate; run the suite and confirm it passes.

### Task 2: UIKit bridge and Home

**Files:** `GymTracker/Views/HomeScreen.swift`, new `GymTracker/Views/ShakeCheckInView.swift`.

- [x] Handle only `motionEnded(.motionShake)` from an active responder and call `AppState.checkIn(source: "shake")` through the gate.
- [x] Add a Home hint; keep the button.
- [x] Build with Xcode and inspect the checked-out UI on simulator.

### Task 3: Evidence

**Files:** `GymTracker/GYM_TRACKER_MASTER.md`, `GymTracker/mockups/home_checked_out.txt`.

- [x] Run Xcode's active test plan and `Tests/run_tests.sh`; record exact counts.
- [x] Mark the feature `Implemented in code; awaiting user confirmation`, with a physical shake check pending.
