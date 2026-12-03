# GymTracker agent instructions

This repository contains the GymTracker iOS app in `GymTracker/` and its project specification in `GymTracker/GYM_TRACKER_MASTER.md`.

## Project conventions

- Preserve the current deployment target (iOS 17) and Swift language mode unless the user requests a migration. Check the target build settings before adopting newer APIs.
- Use SwiftUI for app screens, `@Observable` and `@MainActor` for shared UI state, and Swift concurrency where an async API exists. Avoid third-party dependencies unless the user approves one.
- Keep changes within the requested feature. Follow existing four-space indentation, PascalCase type names, and camelCase members. Avoid force unwraps and silent error handling for persisted user data.
- Use Xcode MCP tools for project inspection, Apple API documentation, builds, and tests when available. Use `DocumentationSearch` before adopting unfamiliar Apple APIs.
- Keep saved visits and gym data intact across app updates. Never delete or reset the app container as part of testing. Treat membership card images and identifiers as private local data.

## Feature completion and testing

- At the end of each Codex work session in this repository, run `python3 Tools/update_codex_time_log.py`. The local `.local/codex_time_log.csv` is ignored by Git. Its automatically calculated hours estimate completed primary Codex activity; add offline work as rows with `source=manual` when known.

- For each feature, add meaningful tests for its core behavior using Swift Testing when an Xcode test target is available. Test UI behavior that cannot be covered by unit tests with XCUIAutomation or a documented device check.
- For every new feature or behavior change, add temporary diagnostic logging that makes failures traceable end to end: log when the feature becomes ready, when its input or event arrives, why an eligibility check accepts or rejects it, when the requested action starts, and whether state changes or persistence succeed or fail. Use stable feature and event names so these steps can be correlated. For high-frequency inputs such as motion samples, log meaningful transitions and recognized events rather than every sample. Never log membership card images, machine codes, personal identifiers, or other private data.
- Keep those feature-specific diagnostic logs until the user explicitly confirms the feature works on their device. After that confirmation, remove only the temporary logs added for that feature; retain unrelated diagnostics and any logging needed for normal operation. Do not treat a passing build, simulator check, or automated test as user acceptance.
- After feature changes, build the Xcode project, run all tests in the active Xcode test plan, and run the existing standalone suite with `Tests/run_tests.sh`. Report the exact pass/fail counts and any test surface that cannot be exercised locally. Do not describe a feature as fully verified if a required device check remains.
- Update the project specification to reflect scope and evidence. For a feature awaiting the user's acceptance, label it `Implemented in code; awaiting user confirmation` and do not mark it complete until the user explicitly confirms it.

## Source guidance

Adapted for this project's existing deployment target and structure from [SwiftAgents AGENTS.md](https://github.com/twostraws/SwiftAgents/blob/main/AGENTS.md). Prefer its modern Swift and SwiftUI practices when they are compatible with this app and the user's instructions.
