#!/usr/bin/env python3
"""Writes DOWNLOAD_INDEX.md listing every file in the project with its size in bytes.
Run last: python3 Tests/make_download_index.py"""
import os, datetime
from zoneinfo import ZoneInfo
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "DOWNLOAD_INDEX.md")
DESC = {
 "GYM_TRACKER_MASTER.md": "Master spec / rebuild anchor (unchanged)",
 "BUILD_LOG.txt": "Linux swiftc log: all passes, per-file counts, real-vs-expected classification",
 "TEST_RESULTS.txt": "Pass/fail per test + totals + run history",
 "SCREEN_INDEX.md": "Index of ASCII mockups",
 "DOWNLOAD_INDEX.md": "This file",
 "GymTracker/Info.plist": "Info.plist with precise location/motion/health usage strings",
 "Tests/main.swift": "Linux test harness (63 tests) for the pure core",
 "Tests/run_tests.sh": "Builds + runs the harness, writes TEST_RESULTS.txt",
 "Tests/make_build_log.py": "Regenerates BUILD_LOG.txt",
 "Tests/make_download_index.py": "Regenerates this index",
 "Tests/FIX_HISTORY.txt": "What was fixed and why (included in BUILD_LOG.txt)",
}
def files():
    out = []
    for d, _, fs in os.walk(ROOT):
        for f in fs:
            rel = os.path.relpath(os.path.join(d, f), ROOT)
            out.append(rel)
    if "DOWNLOAD_INDEX.md" not in out: out.append("DOWNLOAD_INDEX.md")
    return sorted(out)

def render(self_size):
    rows = []
    total = 0
    for rel in files():
        size = self_size if rel == "DOWNLOAD_INDEX.md" else os.path.getsize(os.path.join(ROOT, rel))
        total += size
        desc = DESC.get(rel, "Swift source" if rel.endswith(".swift") else ("ASCII mockup" if rel.startswith("mockups/") else ""))
        rows.append(f"| `{rel}` | {size:,} | {desc} |".replace(",", ",") )
    head = ("# GymTracker — Download Index\n\n"
            f"Generated {datetime.datetime.now(ZoneInfo('America/New_York')).strftime('%Y-%m-%d %H:%M %Z')} by `Tests/make_download_index.py`. "
            "Paths are relative to `gym_tracker/`, and sizes are in bytes.\n\n"
            "Open `GymTracker/` in a new Xcode iOS 17+ SwiftUI project (drag the folders in and use the provided Info.plist), "
            "then follow `GYM_TRACKER_MASTER.md` §15.\n\n"
            f"**{len(rows)} files, {total:,} bytes total.**\n\n"
            "| Path | Bytes | What it is |\n|---|---:|---|\n")
    return head + "\n".join(rows) + "\n"

size = 0
for _ in range(10):                      # iterate until the self-reported size is exact
    text = render(size)
    new = len(text.encode())
    if new == size: break
    size = new
open(OUT, "w").write(text)
assert os.path.getsize(OUT) == size
print(f"wrote {OUT} ({size} bytes)")
