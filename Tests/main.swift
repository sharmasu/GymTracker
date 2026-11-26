//
//  Tests/main.swift — Linux-runnable harness for GymTracker's pure-Swift core.
//
//  Compiled together with the framework-free parts of the app sources (see
//  run_tests.sh). Apple-only code in those files is excluded automatically by
//  `#if canImport(...)` guards, so this exercises the exact production logic.
//

import Foundation

// MARK: - Mini test framework

struct TestFailure: Error, CustomStringConvertible { let description: String }

var results: [(group: String, name: String, passed: Bool, detail: String)] = []
var currentGroup = ""

func expect(_ condition: @autoclosure () -> Bool, _ message: String = "",
            file: StaticString = #file, line: UInt = #line) throws {
    if !condition() { throw TestFailure(description: "line \(line): \(message)") }
}

func expectEqual<T: Equatable>(_ a: T, _ b: T, _ message: String = "", line: UInt = #line) throws {
    if a != b { throw TestFailure(description: "line \(line): expected \(b), got \(a). \(message)") }
}

func group(_ name: String) { currentGroup = name }

func test(_ name: String, _ body: () throws -> Void) {
    do { try body(); results.append((currentGroup, name, true, "")) }
    catch { results.append((currentGroup, name, false, "\(error)")) }
}

@MainActor
func testAsync(_ name: String, _ body: () async throws -> Void) async {
    do { try await body(); results.append((currentGroup, name, true, "")) }
    catch { results.append((currentGroup, name, false, "\(error)")) }
}

// MARK: - Fixtures

var cal = Calendar(identifier: .gregorian)
cal.timeZone = TimeZone(identifier: "America/New_York")!
cal.locale = Locale(identifier: "en_US_POSIX")

func d(_ y: Int, _ m: Int, _ day: Int, _ h: Int = 12, _ min: Int = 0) -> Date {
    cal.date(from: DateComponents(year: y, month: m, day: day, hour: h, minute: min))!
}

let gymId = UUID()

func visit(_ start: Date, minutes: Double?, streak: Int = 0) -> VisitSnapshot {
    VisitSnapshot(gymId: gymId, checkInTime: start,
                  checkOutTime: minutes.map { start.addingTimeInterval($0 * 60) }, streakDay: streak)
}

// MARK: - 1. State machine

group("State machine")

test("transition table: entry + no open visit = checkIn") {
    try expectEqual(VisitStateMachine.decide(.entered, hasOpenVisit: false), .checkIn)
}
test("transition table: exit + open visit = checkOut") {
    try expectEqual(VisitStateMachine.decide(.exited, hasOpenVisit: true), .checkOut)
}
test("transition table: exit + no open visit = ignoredPhantomExit") {
    try expectEqual(VisitStateMachine.decide(.exited, hasOpenVisit: false), .ignoredPhantomExit)
}
test("transition table: entry + open visit = noOpAlreadyCheckedIn") {
    try expectEqual(VisitStateMachine.decide(.entered, hasOpenVisit: true), .noOpAlreadyCheckedIn)
}

test("core: entry opens a visit and sets checkedIn") {
    var core = VisitSessionCore()
    let r = core.handle(.entered, gymId: gymId, now: d(2026, 11, 2, 7), streakDay: 1)
    try expectEqual(r.decision, .checkIn)
    try expectEqual(core.state, .checkedIn)
    try expect(core.openVisit != nil && r.opened == core.openVisit)
    try expectEqual(core.openVisit?.streakDay, 1)
}

test("core: exit closes the open visit with checkout time and duration") {
    var core = VisitSessionCore()
    core.handle(.entered, gymId: gymId, now: d(2026, 11, 2, 7), streakDay: 1)
    let r = core.handle(.exited, gymId: gymId, now: d(2026, 11, 2, 8, 15), streakDay: 0)
    try expectEqual(r.decision, .checkOut)
    try expectEqual(core.state, .checkedOut)
    try expect(core.openVisit == nil)
    try expectEqual(r.closed?.duration, 75 * 60)
}

test("phantom guard: exit with no open visit is silently ignored (no state change)") {
    var core = VisitSessionCore()
    let before = core
    let r = core.handle(.exited, gymId: gymId, now: d(2026, 11, 2, 9), streakDay: 0)
    try expectEqual(r.decision, .ignoredPhantomExit)
    try expect(r.opened == nil && r.closed == nil)
    try expectEqual(core, before)
}

test("phantom guard: double exit after check-out is ignored") {
    var core = VisitSessionCore()
    core.handle(.entered, gymId: gymId, now: d(2026, 11, 2, 7), streakDay: 1)
    core.handle(.exited, gymId: gymId, now: d(2026, 11, 2, 8), streakDay: 0)
    let r = core.handle(.exited, gymId: gymId, now: d(2026, 11, 2, 8, 5), streakDay: 0)
    try expectEqual(r.decision, .ignoredPhantomExit)
    try expectEqual(core.state, .checkedOut)
}

test("entry while open is a no-op (keeps the original visit and check-in time)") {
    var core = VisitSessionCore()
    core.handle(.entered, gymId: gymId, now: d(2026, 11, 2, 7), streakDay: 1)
    let original = core.openVisit
    let r = core.handle(.entered, gymId: gymId, now: d(2026, 11, 2, 7, 30), streakDay: 9)
    try expectEqual(r.decision, .noOpAlreadyCheckedIn)
    try expectEqual(core.openVisit, original)
    try expectEqual(core.openVisit?.checkInTime, d(2026, 11, 2, 7))
}

test("heading never changes the decision (debug only)") {
    for event in [RegionEvent.entered, .exited] {
        for open in [false, true] {
            var a = VisitSessionCore(), b = VisitSessionCore()
            if open {
                a.handle(.entered, gymId: gymId, now: d(2026, 11, 2, 7), streakDay: 1)
                b.handle(.entered, gymId: gymId, now: d(2026, 11, 2, 7), streakDay: 1)
            }
            let ra = a.handle(event, gymId: gymId, now: d(2026, 11, 2, 8), streakDay: 1, heading: nil)
            let rb = b.handle(event, gymId: gymId, now: d(2026, 11, 2, 8), streakDay: 1,
                              heading: HeadingSample(degrees: 180, accuracy: 5, timestamp: d(2026, 11, 2, 8)))
            try expectEqual(ra.decision, rb.decision, "event \(event) open \(open)")
            try expectEqual(a.state, b.state)
            try expect(rb.debugHeading?.degrees == 180, "heading should be carried for logging")
        }
    }
}

test("manual check-in/out obey the same guards") {
    var core = VisitSessionCore()
    try expect(core.manualCheckOut(now: d(2026, 11, 2, 7)) == nil, "manual check-out with nothing open")
    try expect(core.manualCheckIn(gymId: gymId, now: d(2026, 11, 2, 7), streakDay: 1) != nil)
    try expect(core.manualCheckIn(gymId: gymId, now: d(2026, 11, 2, 7, 5), streakDay: 1) == nil, "double check-in")
    try expectEqual(core.manualCheckOut(now: d(2026, 11, 2, 8))?.duration, 3600)
}

test("restore on launch re-adopts an open visit (phone-dies recovery)") {
    var core = VisitSessionCore()
    let open = visit(d(2026, 11, 2, 7), minutes: nil)
    core.restore(openVisit: open)
    try expectEqual(core.state, .checkedIn)
    let r = core.handle(.exited, gymId: gymId, now: d(2026, 11, 2, 9), streakDay: 0)
    try expectEqual(r.decision, .checkOut)
    try expectEqual(r.closed?.id, open.id)
}

test("restore with a closed or missing visit leaves checkedOut") {
    var core = VisitSessionCore()
    core.restore(openVisit: visit(d(2026, 11, 2, 7), minutes: 60))
    try expectEqual(core.state, .checkedOut)
    core.restore(openVisit: nil)
    try expectEqual(core.state, .checkedOut)
}

test("MockLocationService drives the core via onRegionEvent") {
    let loc = MockLocationService()
    var core = VisitSessionCore()
    var decisions: [TransitionDecision] = []
    loc.onRegionEvent = { e in
        decisions.append(core.handle(e, gymId: gymId, now: d(2026, 11, 2, 8), streakDay: 1).decision)
    }
    loc.simulate(.exited)   // phantom
    loc.simulate(.entered)
    loc.simulate(.entered)  // no-op
    loc.simulate(.exited)
    try expectEqual(decisions, [.ignoredPhantomExit, .checkIn, .noOpAlreadyCheckedIn, .checkOut])
}

group("Delayed auto check-in")

test("pending check-in becomes eligible after ten minutes and uses opening time") {
    var pending = DelayedCheckIn()
    let openedAt = d(2026, 11, 2, 7)
    pending.start(at: openedAt)
    try expectEqual(pending.deadline, d(2026, 11, 2, 7, 10))
    try expect(pending.eligibleStart(at: d(2026, 11, 2, 7, 9)) == nil)
    try expectEqual(pending.eligibleStart(at: d(2026, 11, 2, 7, 10)), openedAt)
}

test("repeated inside reports do not restart the countdown") {
    var pending = DelayedCheckIn()
    pending.start(at: d(2026, 11, 2, 7))
    pending.start(at: d(2026, 11, 2, 7, 5))
    try expectEqual(pending.deadline, d(2026, 11, 2, 7, 10))
}

test("leaving the gym cancels pending auto check-in") {
    var pending = DelayedCheckIn()
    pending.start(at: d(2026, 11, 2, 7))
    pending.cancel()
    try expect(pending.deadline == nil)
    try expect(pending.eligibleStart(at: d(2026, 11, 2, 7, 11)) == nil)
}

// MARK: - 2. Streak

group("Streak (one monthly freeze)")

test("no visits = 0") {
    try expectEqual(StreakCalculator.compute(visitDates: [], today: d(2026, 11, 10), calendar: cal).count, 0)
}

test("5 consecutive days ending today = 5, no freeze used") {
    let dates = (6...10).map { d(2026, 11, $0) }
    let r = StreakCalculator.compute(visitDates: dates, today: d(2026, 11, 10), calendar: cal)
    try expectEqual(r.count, 5)
    try expect(r.frozenDays.isEmpty && r.freezeAvailableThisMonth)
}

test("today not visited yet does not break the streak") {
    let dates = (6...9).map { d(2026, 11, $0) }
    let r = StreakCalculator.compute(visitDates: dates, today: d(2026, 11, 10, 6), calendar: cal)
    try expectEqual(r.count, 4)
    try expect(r.frozenDays.isEmpty)
}

test("multiple visits on one day count once") {
    let dates = [d(2026, 11, 9, 7), d(2026, 11, 9, 18), d(2026, 11, 10, 7)]
    try expectEqual(StreakCalculator.compute(visitDates: dates, today: d(2026, 11, 10), calendar: cal).count, 2)
}

test("one missed day is bridged by the monthly freeze") {
    let dates = [6, 7, 9, 10].map { d(2026, 11, $0) }   // missed 8th
    let r = StreakCalculator.compute(visitDates: dates, today: d(2026, 11, 10), calendar: cal)
    try expectEqual(r.count, 4)
    try expectEqual(r.frozenDays, [cal.startOfDay(for: d(2026, 11, 8))])
    try expect(r.freezeUsedThisMonth)
}

test("second missed day in the same month breaks the streak") {
    let dates = [3, 4, 6, 7, 9, 10].map { d(2026, 11, $0) }   // missed 5th and 8th
    let r = StreakCalculator.compute(visitDates: dates, today: d(2026, 11, 10), calendar: cal)
    try expectEqual(r.count, 4, "should stop at the 5th: 10,9,(8 frozen),7,6")
}

test("two consecutive missed days break the streak") {
    let dates = [5, 6, 9, 10].map { d(2026, 11, $0) }   // missed 7th and 8th
    try expectEqual(StreakCalculator.compute(visitDates: dates, today: d(2026, 11, 10), calendar: cal).count, 2)
}

test("freeze resets per calendar month (one miss in Oct + one in Nov survives)") {
    let dates = [28, 29, 31].map { d(2026, 10, $0) } + [1, 3, 4].map { d(2026, 11, $0) } // missed Oct 30, Nov 2
    let r = StreakCalculator.compute(visitDates: dates, today: d(2026, 11, 4), calendar: cal)
    try expectEqual(r.count, 6)
    try expectEqual(r.frozenDays.count, 2)
}

test("yesterday missed + today unvisited: freeze keeps streak alive") {
    let dates = [6, 7, 8].map { d(2026, 11, $0) }
    let r = StreakCalculator.compute(visitDates: dates, today: d(2026, 11, 10, 9), calendar: cal)
    try expectEqual(r.count, 3)
    try expect(r.freezeUsedThisMonth)
}

test("broken streak reports 0 and no dangling freeze") {
    let dates = [1, 2].map { d(2026, 11, $0) }
    let r = StreakCalculator.compute(visitDates: dates, today: d(2026, 11, 10), calendar: cal)
    try expectEqual(r.count, 0)
    try expect(r.frozenDays.isEmpty && !r.freezeUsedThisMonth)
}

test("streakDayForNewCheckIn includes the new visit") {
    let dates = [8, 9].map { d(2026, 11, $0) }
    try expectEqual(StreakCalculator.streakDayForNewCheckIn(existing: dates, now: d(2026, 11, 10, 7), calendar: cal), 3)
}

test("future-dated visits are ignored") {
    let dates = [d(2026, 11, 10), d(2026, 11, 12)]
    try expectEqual(StreakCalculator.compute(visitDates: dates, today: d(2026, 11, 10), calendar: cal).count, 1)
}

// MARK: - 3. Duration math

group("Duration math")

test("nil checkout = nil duration (open visit)") {
    try expect(DurationMath.duration(checkIn: d(2026, 11, 2, 7), checkOut: nil) == nil)
    try expect(visit(d(2026, 11, 2, 7), minutes: nil).duration == nil)
}

test("simple duration 1h15m") {
    try expectEqual(DurationMath.duration(checkIn: d(2026, 11, 2, 7), checkOut: d(2026, 11, 2, 8, 15)), 4500)
}

test("midnight crossing 23:30 -> 00:45 = 75 min and flagged") {
    let a = d(2026, 11, 2, 23, 30), b = d(2026, 11, 3, 0, 45)
    try expectEqual(DurationMath.duration(checkIn: a, checkOut: b), 75 * 60)
    try expect(DurationMath.crossesMidnight(checkIn: a, checkOut: b, calendar: cal))
    try expect(!DurationMath.crossesMidnight(checkIn: d(2026, 11, 2, 7), checkOut: d(2026, 11, 2, 8), calendar: cal))
}

test("DST fall-back night (Nov 1 2026) uses real elapsed time") {
    // 00:30 EDT -> 02:30 EST is 3 real hours.
    try expectEqual(DurationMath.duration(checkIn: d(2026, 11, 1, 0, 30), checkOut: d(2026, 11, 1, 2, 30)), 3 * 3600)
}

test("clock skew (checkout before check-in) clamps to 0") {
    try expectEqual(DurationMath.duration(checkIn: d(2026, 11, 2, 8), checkOut: d(2026, 11, 2, 7)), 0)
}

test("formatting: short and ticker strings") {
    try expectEqual(DurationMath.shortString(4500), "1h 15m")
    try expectEqual(DurationMath.shortString(42 * 60 + 59), "42m")
    try expectEqual(DurationMath.tickerString(3909), "01:05:09")
    try expectEqual(DurationMath.hours(5400), 1.5)
}

test("elapsed ticker never negative") {
    try expectEqual(DurationMath.elapsed(since: d(2026, 11, 2, 8), now: d(2026, 11, 2, 7)), 0)
}

// MARK: - 4. Analytics buffer

group("Analytics buffer")

test("append-only: events accumulate in order with payload") {
    var t = d(2026, 11, 1)
    let buf = InMemoryAnalyticsBuffer(clock: { t })
    buf.log("check_in", ["source": "geofence"])
    t = t.addingTimeInterval(60)
    buf.log("check_out")
    try expectEqual(buf.count, 2)
    try expectEqual(buf.records.map(\.eventName), ["check_in", "check_out"])
    try expectEqual(buf.records[0].payload["source"], "geofence")
    try expect(buf.records[0].timestamp < buf.records[1].timestamp)
}

test("purge(olderThan:) removes only rows older than N days") {
    var t = d(2026, 1, 1)
    let buf = InMemoryAnalyticsBuffer(clock: { t })
    for offset in [0, 10, 40, 60, 89] {           // days after Jan 1
        t = d(2026, 1, 1).addingTimeInterval(Double(offset) * 86_400)
        buf.log("e\(offset)")
    }
    let now = d(2026, 1, 1).addingTimeInterval(90 * 86_400)
    let removed = buf.purge(olderThan: 30, now: now)
    // now = day 90, cutoff = day 60: e0 (90d), e10 (80d), e40 (50d) are older than 30 days;
    // e60 is exactly 30 days old (kept), e89 is 1 day old (kept).
    try expectEqual(removed, 3, "e0, e10 and e40 are > 30 days old")
    try expectEqual(buf.records.map(\.eventName), ["e60", "e89"])
}

test("purge boundary: exactly N days old is kept") {
    let now = d(2026, 3, 1)
    let edge = AnalyticsRetention.cutoff(olderThanDays: 30, now: now)
    let buf = InMemoryAnalyticsBuffer(clock: { edge })
    buf.log("edge")
    try expectEqual(buf.purge(olderThan: 30, now: now), 0)
    try expectEqual(buf.count, 1)
}

test("MVP grows forever when purge is never called") {
    let buf = InMemoryAnalyticsBuffer()
    for i in 0..<5000 { buf.log("zone_event", ["i": "\(i)"]) }
    try expectEqual(buf.count, 5000)
}

test("payload JSON round-trips (SwiftData storage format)") {
    let p = ["a": "1", "b": "two"]
    try expectEqual(AnalyticsRetention.decode(AnalyticsRetention.encode(p)), p)
    try expectEqual(AnalyticsRetention.decode(Data("garbage".utf8)), [:])
}

test("SpyAnalyticsService records names and purge calls") {
    let spy = SpyAnalyticsService()
    spy.log("phantom_exit_ignored")
    spy.purge(olderThan: 30, now: Date())
    try expectEqual(spy.names, ["phantom_exit_ignored"])
    try expectEqual(spy.purgeCalls, [30])
}

// MARK: - 5. Reveal insights

group("Reveal insights")

test("first visit ever -> firstVisit, not a PB") {
    let v = visit(d(2026, 11, 3, 7), minutes: 60)
    let r = Reveal.compute(for: v, history: [v], streak: 1, calendar: cal)
    try expectEqual(r.insight, .firstVisit)
    try expect(!r.isPersonalBest)
    try expectEqual(r.streakCount, 1)
}

test("longest session ever -> longestEver + PB trophy") {
    let h = [visit(d(2026, 11, 2, 7), minutes: 60), visit(d(2026, 11, 3, 7), minutes: 70)]
    let v = visit(d(2026, 11, 4, 7), minutes: 95)
    let r = Reveal.compute(for: v, history: h + [v], streak: 3, calendar: cal)
    try expectEqual(r.insight, .longestEver)
    try expect(r.isPersonalBest)
    try expectEqual(r.insightLine, "Your longest session ever.")
}

test("longest for this weekday -> 'Your longest Tuesday ever.'") {
    // Nov 3 2026 and Nov 10 2026 are Tuesdays.
    let h = [visit(d(2026, 11, 3, 7), minutes: 40),   // Tue
             visit(d(2026, 11, 5, 7), minutes: 120)]  // Thu (overall longest)
    let v = visit(d(2026, 11, 10, 7), minutes: 55)    // Tue
    let r = Reveal.compute(for: v, history: h, streak: 1, calendar: cal)
    try expectEqual(r.insight, .longestWeekday("Tuesday"))
    try expectEqual(r.insightLine, "Your longest Tuesday ever.")
    try expect(!r.isPersonalBest)
}

test("earliest check-in ever (time of day)") {
    let h = [visit(d(2026, 11, 2, 7, 0), minutes: 90), visit(d(2026, 11, 3, 6, 30), minutes: 90)]
    let v = visit(d(2026, 11, 3 + 7, 5, 45), minutes: 30)   // Tue again but shorter than prior Tue
    let r = Reveal.compute(for: v, history: h, streak: 1, calendar: cal)
    try expectEqual(r.insight, .earliestCheckIn)
}

test("otherwise -> Nth visit this month with ordinal") {
    let h = [visit(d(2026, 10, 30, 6), minutes: 200),
             visit(d(2026, 11, 2, 6), minutes: 90),
             visit(d(2026, 11, 3, 6), minutes: 90)]
    let v = visit(d(2026, 11, 4, 7), minutes: 30)   // Wed, but Wed history? none -> no weekday insight
    let r = Reveal.compute(for: v, history: h + [v], streak: 3, calendar: cal)
    try expectEqual(r.insight, .nthVisitThisMonth(3))
    try expectEqual(r.insightLine, "Your 3rd visit this month.")
}

test("open visits in history are not comparison points") {
    let h = [visit(d(2026, 11, 2, 7), minutes: nil)]
    let v = visit(d(2026, 11, 3, 7), minutes: 10)
    try expectEqual(Reveal.compute(for: v, history: h, streak: 1, calendar: cal).insight, .firstVisit)
}

test("ordinals 1st 2nd 3rd 4th 11th 12th 13th 21st 22nd") {
    try expectEqual([1, 2, 3, 4, 11, 12, 13, 21, 22].map(Ordinal.string),
                    ["1st", "2nd", "3rd", "4th", "11th", "12th", "13th", "21st", "22nd"])
}

test("stats: monthly rollup, heatmap, personal bests") {
    let vs = [visit(d(2026, 11, 2, 7), minutes: 60, streak: 1),     // Mon
              visit(d(2026, 11, 3, 5, 50), minutes: 90, streak: 2), // Tue
              visit(d(2026, 11, 10, 7), minutes: nil, streak: 3),   // Tue, open
              visit(d(2026, 10, 30, 8), minutes: 30, streak: 1)]    // Fri, Oct
    let m = VisitStats.monthly(vs, containing: d(2026, 11, 15), calendar: cal)
    try expectEqual(m.visits, 3)
    try expectEqual(m.totalSeconds, 150 * 60)
    try expectEqual(m.averageSeconds, 75 * 60)
    try expectEqual(VisitStats.weekdayHeatmap(vs, calendar: cal), [0, 1, 2, 0, 0, 1, 0])
    try expectEqual(VisitStats.heatLevels([0, 1, 2, 0, 0, 1, 0]), [0, 2, 4, 0, 0, 2, 0])
    let pb = VisitStats.personalBests(vs, calendar: cal)
    try expectEqual(pb.longestSession?.duration, 90 * 60)
    try expectEqual(pb.earliestCheckIn?.checkInTime, d(2026, 11, 3, 5, 50))
    try expectEqual(pb.longestStreak, 3)
}

test("CSV export escapes and orders rows") {
    let v = visit(d(2026, 11, 2, 7), minutes: 61, streak: 1)
    let csv = CSVExport.visits([v], gymName: { _ in "Gold's, Arlington" })
    let lines = csv.split(separator: "\n")
    try expectEqual(lines.count, 2)
    try expectEqual(String(lines[0]), "visit_id,gym,check_in,check_out,duration_minutes,streak_day")
    try expect(lines[1].contains("\"Gold's, Arlington\""), "comma field must be quoted")
    try expect(lines[1].hasSuffix(",61,1"))
}

// MARK: - 6. Stale session

group("Stale session (3 h)")

test("2h59m is not stale") {
    try expect(!StaleSession.isStale(checkIn: d(2026, 11, 2, 7), now: d(2026, 11, 2, 9, 59)))
}
test("exactly 3h is stale") {
    try expect(StaleSession.isStale(checkIn: d(2026, 11, 2, 7), now: d(2026, 11, 2, 10)))
}
test("nudge fires at check-in + 3h, across midnight") {
    try expectEqual(StaleSession.nudgeDate(checkIn: d(2026, 11, 2, 22, 30)), d(2026, 11, 3, 1, 30))
}

// MARK: - 7. Projection

group("First-check-in projection")

test("zero visits -> no projection") {
    try expectEqual(Projection.monthlyVisits(visitsSoFar: 0, now: d(2026, 11, 1), calendar: cal), 0)
    try expect(Projection.message(visitsSoFar: 0, now: d(2026, 11, 1), calendar: cal) == nil)
}
test("first check-in on day 1 uses 7-day minimum window: 1/7*30 -> 4") {
    try expectEqual(Projection.monthlyVisits(visitsSoFar: 1, now: d(2026, 11, 1), calendar: cal), 4)
}
test("3 visits by Nov 7 -> 13 (3/7*30 = 12.9)") {
    try expectEqual(Projection.monthlyVisits(visitsSoFar: 3, now: d(2026, 11, 7), calendar: cal), 13)
}
test("12 visits by Nov 15 -> 24") {
    try expectEqual(Projection.monthlyVisits(visitsSoFar: 12, now: d(2026, 11, 15), calendar: cal), 24)
}
test("never projects below visits so far; message wording") {
    try expectEqual(Projection.monthlyVisits(visitsSoFar: 1, now: d(2026, 2, 28), calendar: cal), 1)
    try expectEqual(Projection.message(visitsSoFar: 3, now: d(2026, 11, 7), calendar: cal),
                    "If you keep this pace, you'll hit 13 visits this month.")
}

// MARK: - 8. Seams & misc

group("Seams and enums")

test("ActivityType unknown raw string decodes to .other (no migration)") {
    try expectEqual(ActivityType(raw: "sled_push"), .other)
    try expectEqual(ActivityType(raw: "farmer_walk"), .farmerWalk)
    let decoded = try JSONDecoder().decode([ActivityType].self, from: Data("[\"incline_walk\",\"kettlebell\"]".utf8))
    try expectEqual(decoded, [.inclineWalk, .other])
}

test("ActivityClassifier: low-confidence walking needs confirmation") {
    let g = ActivityClassifier.classify(MotionSample(walking: true, confidence: .high))
    try expectEqual(g.activity, .inclineWalk)
    try expect(g.needsConfirmation, "walking may be a carry; always confirm")
    let c = ActivityClassifier.classify(MotionSample(cycling: true, confidence: .high))
    try expect(c.activity == .cycling && !c.needsConfirmation)
    try expectEqual(ActivityClassifier.classify(MotionSample(automotive: true, confidence: .high)), .unknown)
}

test("GeofenceSpec clamps radius to 50...80 m") {
    try expectEqual(GeofenceSpec(identifier: "g", latitude: 0, longitude: 0, radiusMeters: 20).radiusMeters, 50)
    try expectEqual(GeofenceSpec(identifier: "g", latitude: 0, longitude: 0, radiusMeters: 200).radiusMeters, 80)
    try expectEqual(GeofenceSpec(identifier: "g", latitude: 0, longitude: 0, radiusMeters: 65).radiusMeters, 65)
}

test("LocationAuthState gate rules") {
    try expect(LocationAuthState.authorizedAlways.allowsBackgroundGeofencing)
    try expect(!LocationAuthState.whileUsing.allowsBackgroundGeofencing)
    try expect(!LocationAuthState.notDetermined.canUseManualMode)
    try expect(LocationAuthState.restricted.canUseManualMode)
}

test("NotificationTiming: median hour, next Sunday, no-guilt copy") {
    try expectEqual(NotificationTiming.preferredHour(checkIns: [], calendar: cal), 18)
    try expectEqual(NotificationTiming.preferredHour(checkIns: [d(2026, 11, 2, 6), d(2026, 11, 3, 7), d(2026, 11, 4, 19)], calendar: cal), 7)
    try expectEqual(NotificationTiming.nextWeeklySummary(after: d(2026, 11, 12, 10), hour: 7, calendar: cal), d(2026, 11, 15, 7))
    try expect(!NotificationTiming.weeklySummaryText(visits: 0, totalSeconds: 0).lowercased().contains("miss"))
    try expectEqual(NotificationTiming.weeklySummaryText(visits: 3, totalSeconds: 4 * 3600 + 1200), "This week: 3 visits, 4h 20m total.")
}

await testAsync("SyncProvider: no-op never throws; recording double counts and fails on demand") {
    let noop = NoOpSyncProvider()
    try await noop.push(); try await noop.pull()
    let rec = RecordingSyncProvider()
    try await rec.push(); try await rec.pull()
    try expect(rec.pushCount == 1 && rec.pullCount == 1)
    rec.shouldFail = true
    var threw = false
    do { try await rec.push() } catch { threw = true }
    try expect(threw)
}

await testAsync("FixedActivityInference replays its script") {
    let inf = FixedActivityInference([ActivityGuess(activity: .weights, confidence: 0.4),
                                      ActivityGuess(activity: .cycling, confidence: 0.9)])
    let a = await inf.currentGuess(), b = await inf.currentGuess(), c = await inf.currentGuess()
    try expect(a.activity == .weights && a.needsConfirmation)
    try expect(b.activity == .cycling && c.activity == .cycling)
}

// MARK: - Report

var out = "GymTracker pure-core test results\n"
out += "Run: \(ISO8601DateFormatter().string(from: Date()))  (fixture calendar: Gregorian, America/New_York)\n\n"
var lastGroup = ""
for r in results {
    if r.group != lastGroup { out += "\n[\(r.group)]\n"; lastGroup = r.group }
    out += "  \(r.passed ? "PASS" : "FAIL")  \(r.name)\(r.passed ? "" : "\n        -> \(r.detail)")\n"
}
let passed = results.filter(\.passed).count
let failed = results.count - passed
out += "\nTOTAL: \(results.count)   PASSED: \(passed)   FAILED: \(failed)\n"
print(out, terminator: "")
exit(failed == 0 ? 0 : 1)
