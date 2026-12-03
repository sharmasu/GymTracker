#!/usr/bin/env python3
"""Estimate GymTracker Codex time from local, completed primary turns.

This counts up to five minutes between consecutive events within a turn. The
cap prevents an idle or suspended Codex turn from counting as hours of work.
The result measures observed Codex activity, not all human development time.
"""

import csv
import glob
import json
from collections import defaultdict
from datetime import datetime
from pathlib import Path
from zoneinfo import ZoneInfo


PROJECT_ROOT = Path(__file__).resolve().parents[1]
LOG_PATH = PROJECT_ROOT / ".local" / "codex_time_log.csv"
TIME_ZONE = ZoneInfo("America/New_York")
MAX_EVENT_GAP_SECONDS = 5 * 60
SESSION_ROOTS = (
    Path.home() / ".codex" / "sessions",
    Path.home() / "Library/Developer/Xcode/CodingAssistant/codex/sessions",
)


def timestamp(value):
    return datetime.fromisoformat(value.replace("Z", "+00:00"))


def session_files():
    for root in SESSION_ROOTS:
        yield from glob.iglob(str(root / "**" / "*.jsonl"), recursive=True)


def is_project_primary_session(metadata):
    source = metadata.get("source") or {}
    return (
        Path(metadata.get("cwd", "")).resolve() == PROJECT_ROOT
        and not metadata.get("agent_path")
        and "subagent" not in source
    )


def completed_turns(path):
    try:
        with open(path, encoding="utf-8") as session:
            first = json.loads(next(session))
            metadata = first.get("payload", {})
            if not is_project_primary_session(metadata):
                return None
            rows = [first]
            rows.extend(json.loads(line) for line in session)
    except (OSError, StopIteration, ValueError, TypeError):
        return None

    turns = []
    current = []
    for row in rows:
        event = row.get("payload", {}).get("type") if row.get("type") == "event_msg" else None
        if event == "task_started":
            current = [row]
        elif current:
            current.append(row)
            if event == "task_complete":
                turns.append(current)
                current = []
    return metadata.get("id"), turns


def estimated_seconds(turn):
    times = [timestamp(row["timestamp"]) for row in turn if row.get("timestamp")]
    return sum(
        min(max((later - earlier).total_seconds(), 0), MAX_EVENT_GAP_SECONDS)
        for earlier, later in zip(times, times[1:])
    )


def existing_manual_rows():
    if not LOG_PATH.exists():
        return []
    with LOG_PATH.open(newline="", encoding="utf-8") as log:
        return [row for row in csv.DictReader(log) if row.get("source") == "manual"]


def main():
    daily = defaultdict(lambda: [0, 0.0])
    seen_sessions = set()
    for path in session_files():
        result = completed_turns(path)
        if result is None:
            continue
        session_id, turns = result
        if session_id in seen_sessions:
            continue
        seen_sessions.add(session_id)
        for turn in turns:
            day = timestamp(turn[0]["timestamp"]).astimezone(TIME_ZONE).date().isoformat()
            daily[day][0] += 1
            daily[day][1] += estimated_seconds(turn)

    manual_rows = existing_manual_rows()
    LOG_PATH.parent.mkdir(parents=True, exist_ok=True)
    with LOG_PATH.open("w", newline="", encoding="utf-8") as log:
        writer = csv.DictWriter(log, fieldnames=["date", "hours", "source", "turns", "note"])
        writer.writeheader()
        for day, (turns, seconds) in sorted(daily.items()):
            writer.writerow({
                "date": day,
                "hours": f"{seconds / 3600:.2f}",
                "source": "codex_estimate",
                "turns": turns,
                "note": "Completed primary turns; event gaps capped at 5 minutes",
            })
        writer.writerows(manual_rows)

    total = sum(seconds for _, seconds in daily.values()) / 3600
    print(f"Updated {LOG_PATH}: {total:.2f} estimated Codex hours across {sum(x[0] for x in daily.values())} completed turns")


if __name__ == "__main__":
    main()
