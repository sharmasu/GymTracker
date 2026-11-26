#!/usr/bin/env python3
"""Generates /workspace/gym_tracker/BUILD_LOG.txt by running swiftc in several passes
and classifying every diagnostic. Re-run any time: python3 Tests/make_build_log.py"""
import os, re, subprocess, datetime, collections
from zoneinfo import ZoneInfo

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SRC = os.path.join(ROOT, "GymTracker")
OUT = os.path.join(ROOT, "BUILD_LOG.txt")

ALL = sorted(os.path.relpath(os.path.join(d, f), SRC)
             for d, _, fs in os.walk(SRC) for f in fs if f.endswith(".swift"))
PURE = ["Models/ActivityType.swift", "Models/VisitState.swift",
        "Services/LocationService.swift", "Services/ActivityInferenceService.swift",
        "Services/AnalyticsService.swift", "Services/SyncProvider.swift",
        "State/AppState.swift", "State/Reveal.swift"]
DIAG = re.compile(r"^(?P<file>[^\s:][^:]*\.swift):(?P<line>\d+):(?P<col>\d+): (?P<kind>error|warning): (?P<msg>.*)$")

def run(args):
    p = subprocess.run(["swiftc"] + args, cwd=SRC, capture_output=True, text=True)
    out = (p.stdout + p.stderr)
    diags = [m.groupdict() for m in map(DIAG.match, out.splitlines()) if m]
    return p.returncode, out, diags

def classify(d):
    if "no such module" in d["msg"]:
        return "expected: missing Apple module"
    return "REAL code issue" if d["kind"] == "error" else "warning"

toolchain = subprocess.run(["swiftc", "--version"], capture_output=True, text=True)
lines = []
w = lines.append

w("GymTracker — Linux compile log")
w("=" * 78)
w(f"Generated: {datetime.datetime.now(ZoneInfo('America/New_York')).strftime('%Y-%m-%d %H:%M %Z')} (America/New_York)")
w(f"Toolchain: {(toolchain.stdout + toolchain.stderr).strip().splitlines()[0]}")
w("           official swift.org release tarball for Debian 13 (x86_64), no Xcode / Apple SDKs")
w("Mode:      -swift-version 5 (matches a default Xcode 15/16 iOS 17 target) unless noted")
w("")
w("READ THIS FIRST")
w("---------------")
w("SwiftUI, SwiftData, CoreLocation, CoreMotion, MapKit, HealthKit, UIKit, CoreImage,")
w("UserNotifications and AppIntents do NOT exist on Linux. Any file importing them fails")
w("with `error: no such module '...'`. Those errors are EXPECTED and are not code bugs.")
w("swiftc treats a missing module as fatal for that compilation, so it stops there and")
w("cannot type-check the Apple-framework code behind it. Only a real Xcode build on the")
w("MacBook can fully verify the 11 Apple-only files and the guarded Apple sections.")
w("")
w("What Linux CAN verify: the pure-Swift core. Mixed files keep their Apple code inside")
w("`#if canImport(<Framework>) || GT_FORCE_APPLE` blocks, so on Linux the framework-free")
w("logic (state machine, streak, durations, reveal, stats, projection, analytics buffer,")
w("protocols + test doubles) compiles and runs for real. Passing -D GT_FORCE_APPLE forces")
w("the guarded Apple sections in, to prove they hit only missing-module errors.")
w("")

summary = collections.OrderedDict()   # file -> Counter
real_issues = []

_seen = set()
def record(diags, section_label):
    for d in diags:
        key = (d["file"], d["line"], d["msg"])
        if key in _seen: continue      # count each unique diagnostic once across passes
        _seen.add(key)
        c = summary.setdefault(d["file"], collections.Counter())
        cls = classify(d)
        c[(section_label, cls)] += 1
        if cls == "REAL code issue":
            real_issues.append((section_label, d))

def section(title, args, label, note=""):
    rc, out, diags = run(args)
    w("")
    w("#" * 78)
    w(f"# {title}")
    w(f"# $ swiftc {' '.join(args) if len(' '.join(args)) < 160 else ' '.join(args[:6]) + ' ... (' + str(len(args)) + ' args)'}")
    if note: w(f"# {note}")
    w(f"# exit code: {rc}   errors: {sum(d['kind']=='error' for d in diags)}   warnings: {sum(d['kind']=='warning' for d in diags)}")
    w("#" * 78)
    w(out.rstrip() if out.strip() else "(no diagnostics)")
    record(diags, label)
    return rc, diags

# Pass 1: all 19 together
section("PASS 1 — all 19 files in one compilation (as shipped)",
        ["-typecheck", "-swift-version", "5"] + ALL, "P1",
        "Stops at the first missing Apple module (fatal), as expected.")

# Pass 2: per file, as shipped, with the pure files as context
per_file = {}
for f in ALL:
    ctx = sorted(set(PURE) | {f})
    rc, out, diags = run(["-typecheck", "-swift-version", "5"] + ctx)
    mine = [d for d in diags if d["file"] == f]
    per_file[f] = (rc, mine)
w("")
w("#" * 78)
w("# PASS 2 — each file individually, AS SHIPPED (pure-core files given as context)")
w("# $ swiftc -typecheck -swift-version 5 <file> <8 pure-core files>")
w("#" * 78)
for f in ALL:
    rc, mine = per_file[f]
    status = "OK (compiles on Linux)" if rc == 0 else "FAILED"
    w(f"\n--- {f}: {status}")
    for d in mine:
        w(f"    {d['file']}:{d['line']}:{d['col']}: {d['kind']}: {d['msg']}   [{classify(d)}]")
    record(mine, "P2")

# Pass 3: per file, Apple sections forced in
w("")
w("#" * 78)
w("# PASS 3 — each file individually with -D GT_FORCE_APPLE (guarded Apple code forced in)")
w("#" * 78)
for f in ALL:
    # File compiled ALONE: import resolution runs before type checking, so the
    # first missing Apple module is reported before any cross-file lookups.
    text = open(os.path.join(SRC, f)).read()
    if "GT_FORCE_APPLE" not in text and not re.search(r"^import (SwiftUI|SwiftData|CoreLocation|CoreMotion|MapKit|UIKit)", text, re.M):
        w(f"\n--- {f}: SKIPPED (contains no Apple-framework code; fully verified in pass 2)")
        continue
    rc, out, diags = run(["-typecheck", "-swift-version", "5", "-D", "GT_FORCE_APPLE", f])
    mine = [d for d in diags if d["file"] == f]
    w(f"\n--- {f}: {'OK' if rc == 0 else 'FAILED'}")
    for d in mine:
        w(f"    {d['file']}:{d['line']}:{d['col']}: {d['kind']}: {d['msg']}   [{classify(d)}]")
    if not mine and rc != 0:
        w("    (no diagnostics in this file itself)")
    if rc != 0 and not any("no such module" in d["msg"] for d in mine):
        w("    NOTE: failed without a missing-module error -> inspect output:")
        w("    " + out.strip().replace("\n", "\n    "))
    record(mine, "P3")

# Pass 4: pure core under Swift 6 strict concurrency
section("PASS 4 — pure core, Swift 6 language mode (strict concurrency)",
        ["-typecheck", "-swift-version", "6"] + PURE, "P4",
        "Informational: checks the core is ready for Swift 6 data-race safety.")

# Pass 5: pure core, warnings-as-errors full object build
section("PASS 5 — pure core, full optimized build with -warnings-as-errors",
        ["-swift-version", "5", "-O", "-warnings-as-errors", "-parse-as-library", "-emit-library",
         "-module-name", "GymTrackerCore", "-o", "/tmp/libGymTrackerCore.so"] + PURE, "P5")

# Summary
w("")
w("=" * 78)
w("SUMMARY (per file, unique diagnostics across all passes)")
w("=" * 78)
w(f"{'file':44} {'missing-module err':>18} {'real err':>9} {'warn':>5}")
tot = collections.Counter()
for f in ALL:
    c = summary.get(f, collections.Counter())
    mm = sum(v for (s, k), v in c.items() if k.startswith("expected"))
    re_ = sum(v for (s, k), v in c.items() if k == "REAL code issue")
    wa = sum(v for (s, k), v in c.items() if k == "warning")
    tot.update({"mm": mm, "re": re_, "wa": wa})
    w(f"{f:44} {mm:>18} {re_:>9} {wa:>5}")
w(f"{'TOTAL':44} {tot['mm']:>18} {tot['re']:>9} {tot['wa']:>5}")
w("")
w(f"Pure-core files compiling cleanly on Linux (pass 2): "
  f"{sum(1 for f in ALL if per_file[f][0] == 0)}/{len(ALL)}  -> "
  + ", ".join(os.path.basename(f) for f in ALL if per_file[f][0] == 0))
w(f"Apple-only files (expected to fail on Linux): "
  + ", ".join(os.path.basename(f) for f in ALL if per_file[f][0] != 0))
w("")
if real_issues:
    w("REAL CODE ISSUES FOUND:")
    for s, d in real_issues:
        w(f"  [{s}] {d['file']}:{d['line']}: {d['msg']}")
else:
    w("REAL CODE ISSUES: none. Every error above is `no such module` for an Apple framework.")
w("")
w("FIX HISTORY")
w("-----------")
for line in open(os.path.join(ROOT, "Tests", "FIX_HISTORY.txt")).read().rstrip().splitlines():
    w(line)
w("")
w("NEXT STEP ON THE MACBOOK: open in Xcode 15+ (iOS 17 SDK) and build. Expect possible")
w("deprecation warnings for CLCircularRegion / startMonitoring(for:) (Apple now prefers")
w("CLMonitor); they are still supported on iOS 17/18. Any other Xcode error is a real bug")
w("Linux could not see.")

open(OUT, "w").write("\n".join(lines) + "\n")
print(f"wrote {OUT}: real issues={len(real_issues)} missing-module errors={tot['mm']} warnings={tot['wa']}")
