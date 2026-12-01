#!/usr/bin/env bash
# Builds and runs the Linux test harness against the pure-Swift core of the
# app sources. Apple-only code inside those files is skipped by
# `#if canImport(...)` guards. Usage: Tests/run_tests.sh [output-file]
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/GymTracker"
OUT="${1:-$ROOT/TEST_RESULTS.txt}"
TEST_TMP="$(mktemp -d)"
BIN="$TEST_TMP/gymtracker_tests"
export CLANG_MODULE_CACHE_PATH="$TEST_TMP/clang-cache"
export SWIFT_MODULE_CACHE_PATH="$TEST_TMP/swift-cache"
trap 'rm -rf "$TEST_TMP"' EXIT

PURE_SOURCES=(
  "$SRC/Models/ActivityType.swift"
  "$SRC/Models/VisitState.swift"
  "$SRC/Models/WorkoutDraft.swift"
  "$SRC/Models/LearnMode.swift"
  "$SRC/Models/MachineAssociation.swift"
  "$SRC/Services/PositionSuggestion.swift"
  "$SRC/Services/LocationService.swift"
  "$SRC/Services/ActivityInferenceService.swift"
  "$SRC/Services/DrivingEvidenceService.swift"
  "$SRC/Services/AnalyticsService.swift"
  "$SRC/Services/SyncProvider.swift"
  "$SRC/State/AppState.swift"
  "$SRC/State/Reveal.swift"
)

{
  echo "== Toolchain: $(swiftc --version 2>&1 | head -1)"
  echo "== Compiling ${#PURE_SOURCES[@]} app source files + Tests/main.swift"
} > "$OUT.build"

if ! swiftc -swift-version 5 -D GT_PURE_TESTS -O "${PURE_SOURCES[@]}" "$ROOT/Tests/main.swift" -o "$BIN" >> "$OUT.build" 2>&1; then
  cat "$OUT.build" > "$OUT"; echo "BUILD FAILED — no tests run" >> "$OUT"; rm -f "$OUT.build"; cat "$OUT"; exit 2
fi
"$BIN" > "$OUT.run"; status=$?
cat "$OUT.build" "$OUT.run" > "$OUT"; rm -f "$OUT.build" "$OUT.run"
cat "$OUT"
exit $status
