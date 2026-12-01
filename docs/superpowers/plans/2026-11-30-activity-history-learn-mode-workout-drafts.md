# Activity History, Learn Mode, and Workout Drafts

**Goal:** Make recorded activity visible, collect opt-in evidence during a visit, and turn explicit plain-English workout details into editable metrics.

**Constraints:** iOS 17 and Swift 5; preserve existing SwiftData visits; no third-party or cloud service; indoor GPS uncertainty is shown, not hidden. New feature diagnostics remain until user acceptance.

## Task 1: Activity history

**Files:** `GymTracker/Views/VisitHistoryScreen.swift`, `GymTracker/Views/StatsScreen.swift`.

- [x] Add saved activity rows to a visit detail; resolve the stable position ID to its current or retired name.
- [x] Rename the Stats history link so the activity view is discoverable.
- [x] Verify the screen on simulator and build/tests.

## Task 2: Workout drafts

**Files:** new pure `WorkoutDraft.swift`, new `WorkoutDraftsScreen.swift`, `GymTracker/Views/ConfigScreen.swift`, `Tests/main.swift`, `Tests/run_tests.sh`.

- [x] Test extraction of explicit duration, incline interval/step, and equipment, plus unknown maximum incline.
- [x] Implement parser and editable template data with local persistence; never manufacture missing values.
- [x] Add Gym navigation and a review-before-save screen; log parse, save, and failure events without logging workout text.

## Task 3: Learn Mode

**Files:** new pure `LearnMode.swift`, Apple-only recorder, `AppState.swift`, Home and history views, `Tests/main.swift`, `Tests/run_tests.sh`.

- [x] Test quality gates and tentative interpretation of three-second samples.
- [x] Capture location with accuracy and age plus movement evidence while checked in and foreground; stop promptly on state changes.
- [x] Persist samples locally, show a visit report, and require confirmation before a guess becomes a recorded activity.
- [x] Add lifecycle, sample quality, inference, and save diagnostics without private coordinates in logs.

## Review Focus

- Old visits and gym positions survive update.
- No indoor foot-scale or track-shape claim from uncertain GPS.
- No duplicate activity event from a suggestion.
- Ambiguous prose retains original wording and marks fields as unknown.
- Sampling stops when the visit ends or app backgrounds.
