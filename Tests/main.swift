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

test("shake check-in is eligible only on active checked-out Home with a saved gym") {
    try expect(ShakeCheckInGate.canCheckIn(appIsActive: true, homeIsVisible: true,
                                           visitState: .checkedOut, hasGym: true))
    try expect(!ShakeCheckInGate.canCheckIn(appIsActive: false, homeIsVisible: true,
                                            visitState: .checkedOut, hasGym: true))
    try expect(!ShakeCheckInGate.canCheckIn(appIsActive: true, homeIsVisible: false,
                                            visitState: .checkedOut, hasGym: true))
    try expect(!ShakeCheckInGate.canCheckIn(appIsActive: true, homeIsVisible: true,
                                            visitState: .checkedIn, hasGym: true))
    try expect(!ShakeCheckInGate.canCheckIn(appIsActive: true, homeIsVisible: true,
                                            visitState: .checkedOut, hasGym: false))
}

test("deliberate alternating phone motion detects one shake") {
    var detector = ShakeMotionDetector()
    try expect(!detector.ingest(x: 1.1, y: 0, z: 0, at: 0))
    try expect(!detector.ingest(x: 1.0, y: 0, z: 0, at: 0.06))
    try expect(!detector.ingest(x: -1.2, y: 0, z: 0, at: 0.22))
    try expect(detector.ingest(x: 1.1, y: 0, z: 0, at: 0.43))
    try expect(!detector.ingest(x: -1.2, y: 0, z: 0, at: 0.62))
}

test("a jolt and widely spaced motion do not check in") {
    var detector = ShakeMotionDetector()
    try expect(!detector.ingest(x: 1.3, y: 0, z: 0, at: 0))
    try expect(!detector.ingest(x: 0.3, y: 0, z: 0, at: 0.2))
    try expect(!detector.ingest(x: -1.2, y: 0, z: 0, at: 2))
    try expect(!detector.ingest(x: 1.2, y: 0, z: 0, at: 4))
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

test("manual check-in pin calibration requires a fresh accurate nearby fix") {
    let now = d(2026, 11, 2, 7)
    let gym = GeofenceSpec(identifier: gymId.uuidString, latitude: 38.0,
                           longitude: -77.0, radiusMeters: 65)
    let good = LocationFix(latitude: 38.001, longitude: -77.0,
                           horizontalAccuracy: 25, timestamp: now)
    try expectEqual(GymPinCalibration.rejection(for: good, gym: gym, now: now), nil)
    var poor = good
    poor.horizontalAccuracy = 100
    try expectEqual(GymPinCalibration.rejection(for: poor, gym: gym, now: now), .inaccurate)
    var old = good
    old.timestamp = now.addingTimeInterval(-90)
    try expectEqual(GymPinCalibration.rejection(for: old, gym: gym, now: now), .stale)
    var far = good
    far.latitude = 38.01
    try expectEqual(GymPinCalibration.rejection(for: far, gym: gym, now: now), .tooFar)
}

test("automatic check-in defaults on without overriding an explicit choice") {
    try expect(AutoCheckInPreference.isEnabled(storedValue: nil))
    try expect(AutoCheckInPreference.isEnabled(storedValue: true))
    try expect(!AutoCheckInPreference.isEnabled(storedValue: false))
}

test("pending check-in becomes eligible after five minutes and uses arrival time") {
    var pending = DelayedCheckIn()
    let openedAt = d(2026, 11, 2, 7)
    pending.start(at: openedAt)
    try expectEqual(pending.deadline, d(2026, 11, 2, 7, 5))
    try expect(pending.eligibleStart(at: d(2026, 11, 2, 7, 4)) == nil)
    try expectEqual(pending.eligibleStart(at: d(2026, 11, 2, 7, 5)), openedAt)
}

test("repeated inside reports do not restart the countdown") {
    var pending = DelayedCheckIn()
    pending.start(at: d(2026, 11, 2, 7))
    pending.start(at: d(2026, 11, 2, 7, 5))
    try expectEqual(pending.deadline, d(2026, 11, 2, 7, 5))
}

group("Delayed auto check-out")

test("automatic boundary state machine never starts exit without an open visit") {
    try expectEqual(AutomaticVisitAction.decide(inside: false, hasOpenVisit: false,
                                                autoCheckInEnabled: true, authorization: .authorizedAlways,
                                                appIsActive: true), .cancelEntry)
    try expectEqual(AutomaticVisitAction.decide(inside: false, hasOpenVisit: true,
                                                autoCheckInEnabled: true, authorization: .authorizedAlways,
                                                appIsActive: true), .waitOutside)
    try expectEqual(AutomaticVisitAction.decide(inside: true, hasOpenVisit: true,
                                                autoCheckInEnabled: true, authorization: .authorizedAlways,
                                                appIsActive: true), .cancelExit)
    try expectEqual(AutomaticVisitAction.decide(inside: true, hasOpenVisit: false,
                                                autoCheckInEnabled: true, authorization: .authorizedAlways,
                                                appIsActive: true), .waitInside)
}

test("while using location starts automatic check-in only while app is active") {
    try expectEqual(AutomaticVisitAction.decide(inside: true, hasOpenVisit: false,
                                                autoCheckInEnabled: true, authorization: .whileUsing,
                                                appIsActive: true), .waitInside)
    try expectEqual(AutomaticVisitAction.decide(inside: true, hasOpenVisit: false,
                                                autoCheckInEnabled: true, authorization: .whileUsing,
                                                appIsActive: false), .cancelEntry)
    try expectEqual(AutomaticVisitAction.decide(inside: true, hasOpenVisit: false,
                                                autoCheckInEnabled: true, authorization: .denied,
                                                appIsActive: true), .cancelEntry)
    try expectEqual(AutomaticVisitAction.decide(inside: true, hasOpenVisit: false,
                                                autoCheckInEnabled: false, authorization: .whileUsing,
                                                appIsActive: true), .cancelEntry)
    try expectEqual(AutomaticVisitAction.decide(inside: true, hasOpenVisit: false,
                                                autoCheckInEnabled: true, authorization: .authorizedAlways,
                                                appIsActive: false), .waitInside)
}

test("configurable check-in and check-out delays set the deadlines") {
    let start = d(2026, 11, 2, 8)
    var entry = DelayedCheckIn()
    entry.start(at: start, delayMinutes: 8)
    try expectEqual(entry.deadline, start.addingTimeInterval(480))
    var exit = DelayedCheckOut()
    exit.start(visitID: UUID(), at: start, delayMinutes: 12)
    try expectEqual(exit.deadline, start.addingTimeInterval(720))
}

test("outside alone does not close a visit even after the delay") {
    let id = UUID()
    let start = d(2026, 11, 2, 8)
    var pending = DelayedCheckOut()
    pending.start(visitID: id, at: start)
    try expect(pending.eligibleEnd(for: id, at: start.addingTimeInterval(600),
                                   isOutside: true, isDriving: false) == nil)
    try expect(pending.eligibleEnd(for: id, at: start.addingTimeInterval(60),
                                   isOutside: true, isDriving: true) == nil)
    try expectEqual(pending.eligibleEnd(for: id, at: start.addingTimeInterval(300),
                                        isOutside: true, isDriving: true), start.addingTimeInterval(300))
}

test("countdown rounds up remaining seconds and never shows negative time") {
    let deadline = d(2026, 11, 30, 12, 5)
    try expectEqual(BoundaryCountdown.remainingSeconds(until: deadline, at: d(2026, 11, 30, 12)), 300)
    try expectEqual(BoundaryCountdown.remainingSeconds(until: deadline, at: deadline.addingTimeInterval(-0.1)), 1)
    try expectEqual(BoundaryCountdown.remainingSeconds(until: deadline, at: deadline.addingTimeInterval(2)), 0)
    try expectEqual(BoundaryCountdown.label(until: deadline, at: d(2026, 11, 30, 12)), "5:00")
}

test("outside for five minutes without driving keeps the matching visit open") {
    let visitID = UUID()
    let start = d(2026, 11, 2, 8)
    var pending = DelayedCheckOut()
    pending.start(visitID: visitID, at: start)
    try expect(pending.eligibleEnd(for: visitID, at: start.addingTimeInterval(299),
                                   isOutside: true, isDriving: false) == nil)
    try expect(pending.eligibleEnd(for: visitID, at: start.addingTimeInterval(600),
                                   isOutside: true, isDriving: false) == nil)
}

test("driving corroborates only a completed outside countdown for the matching visit") {
    let visitID = UUID()
    let start = d(2026, 11, 2, 8)
    var pending = DelayedCheckOut()
    pending.start(visitID: visitID, at: start)
    try expect(pending.eligibleEnd(for: visitID, at: start.addingTimeInterval(60),
                                   isOutside: false, isDriving: true) == nil)
    try expect(pending.eligibleEnd(for: visitID, at: start.addingTimeInterval(60),
                                   isOutside: true, isDriving: true) == nil)
    try expect(pending.eligibleEnd(for: UUID(), at: start.addingTimeInterval(600),
                                   isOutside: true, isDriving: true) == nil)
    try expectEqual(pending.eligibleEnd(for: visitID, at: start.addingTimeInterval(600),
                                        isOutside: true, isDriving: true), start.addingTimeInterval(600))
}

test("re-entering cancels pending check-out") {
    let visitID = UUID()
    let start = d(2026, 11, 2, 8)
    var pending = DelayedCheckOut()
    pending.start(visitID: visitID, at: start)
    pending.start(visitID: visitID, at: start.addingTimeInterval(120))
    try expectEqual(pending.deadline, start.addingTimeInterval(300))
    pending.cancel()
    try expect(pending.eligibleEnd(for: visitID, at: start.addingTimeInterval(600),
                                   isOutside: true, isDriving: false) == nil)
}

test("pending check-out survives encoding for process restart") {
    let visitID = UUID()
    var pending = DelayedCheckOut()
    pending.start(visitID: visitID, at: d(2026, 11, 2, 8))
    let restored = try JSONDecoder().decode(DelayedCheckOut.self, from: JSONEncoder().encode(pending))
    try expectEqual(restored, pending)
}

test("automotive evidence requires high confidence") {
    try expect(!DrivingEvidence.qualifies(MotionSample(automotive: true, confidence: .medium)))
    try expect(DrivingEvidence.qualifies(MotionSample(automotive: true, confidence: .high)))
    try expect(!DrivingEvidence.qualifies(MotionSample(walking: true, confidence: .high)))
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

test("checkout trace records visit identity and decision evidence without coordinates") {
    let analytics = InMemoryAnalyticsBuffer(clock: { d(2026, 12, 1, 9) })
    let visitID = UUID()
    CheckoutTrace(visitID: visitID, stage: .drivingChecked, isOutside: true,
                  isDriving: false, deadline: d(2026, 12, 1, 9, 5))
        .record(in: analytics)
    guard let record = analytics.records.first else {
        throw TestFailure(description: "missing checkout trace")
    }
    try expectEqual(record.eventName, "checkout_trace")
    try expectEqual(record.payload["visit_id"], visitID.uuidString)
    try expectEqual(record.payload["stage"], "driving_checked")
    try expectEqual(record.payload["outside"], "true")
    try expectEqual(record.payload["driving"], "false")
    try expectEqual(record.payload["deadline"], "2026-12-01T14:05:00Z")
    try expect(record.payload["latitude"] == nil && record.payload["longitude"] == nil)
}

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

test("weekday heatmap counts a gym day once despite nearby or separate visits") {
    let sameDay = [
        visit(d(2026, 11, 2, 7), minutes: 60),
        visit(d(2026, 11, 2, 8, 2), minutes: 1),
        visit(d(2026, 11, 2, 18), minutes: 45),
        visit(d(2026, 11, 3, 7), minutes: 30)
    ]
    try expectEqual(VisitStats.weekdayHeatmap(sameDay, calendar: cal), [0, 1, 1, 0, 0, 0, 0])
}

test("visit merge spans selected visits and keeps earliest stable identity") {
    let first = visit(d(2026, 12, 1, 7, 25), minutes: 8)
    let second = visit(d(2026, 12, 1, 7, 40), minutes: 13)
    let third = visit(d(2026, 12, 1, 8, 38), minutes: 14)
    let plan = try VisitMergePlan([third, first, second], calendar: cal)
    try expectEqual(plan.primaryID, first.id)
    try expectEqual(plan.sourceIDs, [second.id, third.id])
    try expectEqual(plan.checkIn, first.checkInTime)
    try expectEqual(plan.checkOut, third.checkOutTime)
}

test("visit merge rejects an open visit and a different day") {
    let first = visit(d(2026, 12, 1, 7), minutes: 20)
    let open = visit(d(2026, 12, 1, 8), minutes: nil)
    let tomorrow = visit(d(2026, 12, 2, 7), minutes: 20)
    do {
        _ = try VisitMergePlan([first, open], calendar: cal)
        throw TestFailure(description: "open visit should not merge")
    } catch VisitMergeError.openVisit {}
    do {
        _ = try VisitMergePlan([first, tomorrow], calendar: cal)
        throw TestFailure(description: "different days should not merge")
    } catch VisitMergeError.differentDay {}
}

test("visit merge reassigns Learn Mode reports without changing evidence") {
    let retainedID = UUID()
    let oldID = UUID()
    var session = LearnSession(visitID: oldID, startedAt: d(2026, 12, 1, 8))
    session.samples = [LearnSample(time: d(2026, 12, 1, 8, 1), steps: 30,
                                   latitude: nil, longitude: nil,
                                   horizontalAccuracy: nil, locationAgeSeconds: nil)]
    let result = LearnSessionMerge.reassign([session], from: [oldID], to: retainedID)
    try expectEqual(result[0].id, session.id)
    try expectEqual(result[0].visitID, retainedID)
    try expectEqual(result[0].samples, session.samples)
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

group("Positions and suggestions")

let treadmill = UUID()
let track = UUID()
let saturday = 7
let positionRows = [
    PositionRecord(id: treadmill, name: "Treadmill 3", code: " MACHINE-123 ", usualActivity: .inclineWalk),
    PositionRecord(id: track, name: "Indoor track", code: nil, usualActivity: .farmerWalk)
]

test("machine code match trims whitespace and preserves stable position identity") {
    try expectEqual(PositionMatcher.matches(code: "MACHINE-123", positions: positionRows).map(\.id), [treadmill])
}

test("duplicate machine codes return every candidate instead of choosing one") {
    let duplicate = PositionRecord(id: UUID(), name: "Treadmill 4", code: "MACHINE-123", usualActivity: nil)
    try expectEqual(PositionMatcher.matches(code: "MACHINE-123", positions: positionRows + [duplicate]).count, 2)
}

test("retired positions do not match new scans") {
    let retired = PositionRecord(id: treadmill, name: "Treadmill 3", code: "MACHINE-123", usualActivity: nil, isRetired: true)
    try expect(PositionMatcher.matches(code: "MACHINE-123", positions: [retired]).isEmpty)
}

test("same weekday confirmed activity outranks other days") {
    let logs = [
        PositionActivityLog(positionID: treadmill, activity: .cycling, weekday: 7, date: d(2026, 11, 21)),
        PositionActivityLog(positionID: treadmill, activity: .weights, weekday: 2, date: d(2026, 11, 23)),
        PositionActivityLog(positionID: treadmill, activity: .weights, weekday: 3, date: d(2026, 11, 24))
    ]
    let suggestion = PositionSuggester.activity(for: treadmill, history: logs, weekday: saturday, usualActivity: .inclineWalk)
    try expectEqual(suggestion?.activity, .cycling)
    try expectEqual(suggestion?.reason, .sameWeekday)
}

test("usual activity is used when position has no history") {
    let suggestion = PositionSuggester.activity(for: track, history: [], weekday: saturday, usualActivity: .farmerWalk)
    try expectEqual(suggestion?.activity, .farmerWalk)
    try expectEqual(suggestion?.reason, .usualActivity)
}

test("current visit does not become previous-visit evidence") {
    let currentVisit = UUID()
    let logs = [PositionActivityLog(visitID: currentVisit, positionID: treadmill,
                                    activity: .cycling, weekday: saturday,
                                    date: d(2026, 11, 28))]
    let suggestion = PositionSuggester.activity(for: treadmill, history: logs,
                                                weekday: saturday, usualActivity: .inclineWalk,
                                                excludingVisitID: currentVisit)
    try expectEqual(suggestion?.activity, .inclineWalk)
    try expectEqual(suggestion?.reason, .usualActivity)
    let oneEarlierVisit = PositionActivityLog(positionID: treadmill,
                                              activity: .inclineWalk, weekday: saturday,
                                              date: d(2026, 11, 21))
    try expect(PositionSuggester.position(from: positionRows,
                                         history: [oneEarlierVisit] + logs,
                                         weekday: saturday,
                                         excludingVisitID: currentVisit) == nil)
}

test("equal weekday counts choose the more recent confirmed activity") {
    let logs = [
        PositionActivityLog(positionID: treadmill, activity: .weights,
                            weekday: saturday, date: d(2026, 11, 14)),
        PositionActivityLog(positionID: treadmill, activity: .cycling,
                            weekday: saturday, date: d(2026, 11, 21))
    ]
    try expectEqual(PositionSuggester.activity(for: treadmill, history: logs,
                                               weekday: saturday, usualActivity: nil)?.activity, .cycling)
}

test("tied position evidence gives no automatic prompt") {
    let logs = [
        PositionActivityLog(positionID: treadmill, activity: .inclineWalk, weekday: saturday, date: d(2026, 11, 7)),
        PositionActivityLog(positionID: treadmill, activity: .inclineWalk, weekday: saturday, date: d(2026, 11, 14)),
        PositionActivityLog(positionID: track, activity: .farmerWalk, weekday: saturday, date: d(2026, 11, 7)),
        PositionActivityLog(positionID: track, activity: .farmerWalk, weekday: saturday, date: d(2026, 11, 14))
    ]
    try expect(PositionSuggester.position(from: positionRows, history: logs, weekday: saturday) == nil)
}

test("automatic position suggestion needs repeated same-weekday evidence") {
    let one = [PositionActivityLog(positionID: treadmill, activity: .inclineWalk, weekday: 7, date: d(2026, 11, 21))]
    try expect(PositionSuggester.position(from: positionRows, history: one, weekday: saturday) == nil)
    let two = one + [PositionActivityLog(positionID: treadmill, activity: .inclineWalk, weekday: 7, date: d(2026, 11, 14))]
    try expectEqual(PositionSuggester.position(from: positionRows, history: two, weekday: saturday)?.positionID, treadmill)
}

test("pausing twice in one visit does not count as two visits for a position prompt") {
    let oneVisit = UUID()
    let logs = [
        PositionActivityLog(visitID: oneVisit, positionID: treadmill, activity: .inclineWalk,
                            weekday: saturday, date: d(2026, 11, 21, 10)),
        PositionActivityLog(visitID: oneVisit, positionID: treadmill, activity: .inclineWalk,
                            weekday: saturday, date: d(2026, 11, 21, 11))
    ]
    try expect(PositionSuggester.position(from: positionRows, history: logs, weekday: saturday) == nil)
}

test("legacy activity events with unknown zone IDs do not influence position suggestions") {
    let legacy = [PositionActivityLog(positionID: UUID(), activity: .cycling, weekday: 7, date: d(2026, 11, 21))]
    try expectEqual(PositionSuggester.activity(for: treadmill, history: legacy, weekday: saturday, usualActivity: .inclineWalk)?.activity, .inclineWalk)
    try expect(PositionSuggester.position(from: positionRows, history: legacy, weekday: saturday) == nil)
}

test("activity segment starts only on an explicit start action") {
    var session = ActivitySessionCore()
    try expect(session.active == nil)
    let change = session.start(positionID: treadmill, activity: .inclineWalk, at: d(2026, 11, 28, 10))
    try expect(change.closed == nil)
    try expectEqual(session.active?.positionID, treadmill)
}

test("pausing closes the active segment and resume creates a new one") {
    var session = ActivitySessionCore()
    let first = session.start(positionID: treadmill, activity: .inclineWalk, at: d(2026, 11, 28, 10)).started
    try expectEqual(session.pause()?.id, first.id)
    try expect(session.active == nil)
    let resumed = session.resume(at: d(2026, 11, 28, 10, 10))
    try expectEqual(resumed?.positionID, treadmill)
    try expect(resumed?.id != first.id)
}

test("switching positions closes the prior segment") {
    var session = ActivitySessionCore()
    let first = session.start(positionID: treadmill, activity: .inclineWalk, at: d(2026, 11, 28, 10)).started
    let change = session.start(positionID: track, activity: .farmerWalk, at: d(2026, 11, 28, 11))
    try expectEqual(change.closed?.id, first.id)
    try expectEqual(change.started.positionID, track)
}

test("finishing and restoring a segment keep its stable ID") {
    var session = ActivitySessionCore()
    let first = session.start(positionID: treadmill, activity: .inclineWalk, at: d(2026, 11, 28, 10)).started
    var restored = ActivitySessionCore()
    restored.restore(first)
    try expectEqual(restored.finish()?.id, first.id)
    try expect(restored.active == nil)
}

group("Workout drafts")

test("plain English incline routine extracts explicit metrics and leaves maximum unknown") {
    let text = "I walk on a treadmill for 60 mins. Every 3 mins I raise incline by 3 points until max incline, then reduce by 3 points to 0."
    let draft = WorkoutDraftParser.parse(name: "Incline workout zone 3", description: text)
    try expectEqual(draft.durationMinutes, 60)
    try expectEqual(draft.intervalMinutes, 3)
    try expectEqual(draft.inclineUpPoints, 3)
    try expectEqual(draft.inclineDownPoints, 3)
    try expect(draft.maximumIncline == nil)
    try expectEqual(draft.setting, .treadmill)
    try expectEqual(draft.originalDescription, text)
}

test("track workout preserves optional kettlebell choice and unknown duration") {
    let draft = WorkoutDraftParser.parse(name: "Walking track", description: "I walk on the track either without weights or with kettle bells for x mins.")
    try expectEqual(draft.setting, .track)
    try expectEqual(draft.equipment, .optionalKettlebells)
    try expect(draft.durationMinutes == nil)
}

test("track workout extracts an explicitly stated kettlebell weight") {
    let draft = WorkoutDraftParser.parse(name: "Weighted walk", description: "Walk the track for 25 minutes with 20 lb kettle bells.")
    try expectEqual(draft.weightAmount, 20)
    try expectEqual(draft.weightUnit, "lb")
}

test("workout drafts survive local save and reload") {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = WorkoutDraftStore(url: directory.appending(path: "drafts.json"))
    let draft = WorkoutDraftParser.parse(name: "Track walk", description: "Walk on track for 20 minutes with kettlebells")
    try store.save([draft])
    try expectEqual(store.load(), [draft])
}

group("Learn Mode")

test("fifteen minutes of sustained steps suggests walking without naming a machine") {
    let start = d(2026, 11, 30, 9)
    var session = LearnSession(visitID: UUID(), startedAt: start)
    session.samples = (0...5).map { index in
        LearnSample(time: start.addingTimeInterval(Double(index) * 180), steps: index * 160,
                    latitude: nil, longitude: nil, horizontalAccuracy: nil, locationAgeSeconds: nil)
    }
    try expectEqual(LearningAnalyzer.interpret(session), .walkingPattern)
}

test("poor indoor location fixes do not count as reliable position evidence") {
    let start = d(2026, 11, 30, 9)
    let samples = [
        LearnSample(time: start, steps: 0, latitude: 38.0, longitude: -77.0,
                    horizontalAccuracy: 30, locationAgeSeconds: 1),
        LearnSample(time: start.addingTimeInterval(3), steps: 2, latitude: 38.0001, longitude: -77.0,
                    horizontalAccuracy: 4, locationAgeSeconds: 20)
    ]
    try expectEqual(LearningAnalyzer.usableLocationCount(samples), 0)
}

test("learned period cannot duplicate an already recorded activity period") {
    let start = d(2026, 11, 30, 9)
    let event = ZoneEventSnapshot(id: UUID(), visitId: UUID(), zoneId: UUID(),
                                  activityTypeRaw: ActivityType.inclineWalk.rawValue,
                                  startTime: start.addingTimeInterval(300),
                                  endTime: start.addingTimeInterval(600),
                                  confidence: 1, sourceRaw: ZoneEventSource.confirmed.rawValue)
    try expect(LearningAnalyzer.overlapsExistingActivity([event],
                                                         from: start, to: start.addingTimeInterval(900)))
    try expect(!LearningAnalyzer.overlapsExistingActivity([event],
                                                          from: start.addingTimeInterval(900),
                                                          to: start.addingTimeInterval(1200)))
}

test("learn samples survive local save and reload") {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = LearnSessionStore(url: directory.appending(path: "sessions.json"))
    var session = LearnSession(visitID: UUID(), startedAt: d(2026, 11, 30, 9))
    session.samples = [LearnSample(time: session.startedAt, steps: 0,
                                   latitude: nil, longitude: nil,
                                   horizontalAccuracy: nil, locationAgeSeconds: nil)]
    try store.save([session])
    try expectEqual(store.load(), [session])
}

test("older learn sessions decode without interruption metadata") {
    let start = d(2026, 11, 30, 9)
    let session = LearnSession(visitID: UUID(), startedAt: start)
    let data = try JSONEncoder().encode([session])
    let decoded = try JSONDecoder().decode([LearnSession].self, from: data)
    try expectEqual(decoded.first?.wasInterrupted, nil)
    try expectEqual(decoded.first?.visitID, session.visitID)
}

test("sparse step events can show walking without location fixes") {
    let start = d(2026, 11, 30, 9)
    var session = LearnSession(visitID: UUID(), startedAt: start)
    session.endedAt = start.addingTimeInterval(20 * 60)
    session.samples = [
        LearnSample(time: start, steps: 0, latitude: nil, longitude: nil,
                    horizontalAccuracy: nil, locationAgeSeconds: nil),
        LearnSample(time: start.addingTimeInterval(20 * 60), steps: 800,
                    latitude: nil, longitude: nil, horizontalAccuracy: nil, locationAgeSeconds: nil)
    ]
    try expectEqual(LearningAnalyzer.interpret(session), .walkingPattern)
}

test("reconciled steps may arrive out of timestamp order") {
    let start = d(2026, 11, 30, 9)
    var session = LearnSession(visitID: UUID(), startedAt: start)
    session.endedAt = start.addingTimeInterval(20 * 60)
    session.samples = [
        LearnSample(time: start.addingTimeInterval(20 * 60), steps: 800,
                    latitude: nil, longitude: nil, horizontalAccuracy: nil, locationAgeSeconds: nil),
        LearnSample(time: start.addingTimeInterval(10 * 60), steps: 350,
                    latitude: nil, longitude: nil, horizontalAccuracy: nil, locationAgeSeconds: nil)
    ]
    try expectEqual(LearningAnalyzer.interpret(session), .walkingPattern)
}

test("map path keeps accurate fixes and separates long gaps") {
    let start = d(2026, 11, 30, 9)
    let samples = [
        LearnSample(time: start, steps: nil, latitude: 38.0, longitude: -77.0,
                    horizontalAccuracy: 5, locationAgeSeconds: 0),
        LearnSample(time: start.addingTimeInterval(8), steps: nil,
                    latitude: 38.00001, longitude: -77.0,
                    horizontalAccuracy: 5, locationAgeSeconds: 0),
        LearnSample(time: start.addingTimeInterval(120), steps: nil,
                    latitude: 38.00002, longitude: -77.0,
                    horizontalAccuracy: 5, locationAgeSeconds: 0),
        LearnSample(time: start.addingTimeInterval(121), steps: nil,
                    latitude: 39.0, longitude: -77.0,
                    horizontalAccuracy: 50, locationAgeSeconds: 0)
    ]
    let segments = LearningAnalyzer.pathSegments(samples)
    try expectEqual(segments.map(\.count), [2, 1])
    try expectEqual(LearningAnalyzer.usableLocationCount(samples), 3)
}

test("map path is empty when all indoor fixes are imprecise") {
    let sample = LearnSample(time: d(2026, 11, 30, 9), steps: nil,
                             latitude: 38, longitude: -77,
                             horizontalAccuracy: 35, locationAgeSeconds: 0)
    try expectEqual(LearningAnalyzer.pathSegments([sample]).count, 0)
}

group("Machine identification")

test("capture plan reuses a connected machine and joins its inspection") {
    let machine = UUID()
    let other = UUID()
    try expectEqual(FTMSCapturePlan.decide(machineID: machine, verifyingID: nil,
                                           capturingID: nil, isConnected: true), .reuseConnection)
    try expectEqual(FTMSCapturePlan.decide(machineID: machine, verifyingID: machine,
                                           capturingID: nil, isConnected: true), .joinInspection)
    try expectEqual(FTMSCapturePlan.decide(machineID: machine, verifyingID: nil,
                                           capturingID: machine, isConnected: true), .alreadyCapturing)
    try expectEqual(FTMSCapturePlan.decide(machineID: machine, verifyingID: other,
                                           capturingID: nil, isConnected: false), .busyOtherMachine)
}

test("treadmill data summary decodes speed and distance from saved values") {
    let machine = UUID()
    let first = FTMSCaptureRecord(machineID: machine, event: "value", characteristic: "2ACD",
                                  valueHex: "FE0700007F022E09000000FF7FAE00000000007500FFFFFF00212B05")
    let latest = FTMSCaptureRecord(machineID: machine, event: "value", characteristic: "2ACD",
                                   valueHex: "FE07820177024E09000000FF7FAE00000000007700FFFFFF001C4F05")
    let summary = FTMSTreadmillSummary(records: [first, latest])
    try expectEqual(summary.count, 2)
    try expectEqual(summary.latestSpeedKPH, 3.86)
    try expectEqual(summary.latestDistanceMeters, 2382)
}

test("Woodway treadmill data shows available readings without a false heart rate") {
    let reading = FTMSTreadmillReading(hex: "FE07820177024E09000000FF7FAE00000000007700FFFFFF001C4F05")
    try expectEqual(reading?.speedKPH, 3.86)
    try expectEqual(reading?.averageSpeedKPH, 6.31)
    try expectEqual(reading?.distanceMeters, 2382)
    try expectEqual(reading?.inclinePercent, 0.0)
    try expectEqual(reading?.positiveElevationMeters, 17.4)
    try expectEqual(reading?.negativeElevationMeters, 0.0)
    try expectEqual(reading?.heartRateBPM, nil)
    try expectEqual(reading?.elapsedSeconds, 1359)
    try expectEqual(reading?.elapsedIsInferred, true)
    try expectEqual(reading?.isStandardLength, false)
}

test("complete treadmill data can show a heart rate") {
    let reading = FTMSTreadmillReading(hex: "FE07820177024E09000000FF7FAE00000000007700FFFFFF001C802A4F05")
    try expectEqual(reading?.heartRateBPM, 128)
    try expectEqual(reading?.elapsedSeconds, 1359)
    try expectEqual(reading?.elapsedIsInferred, false)
    try expectEqual(reading?.isStandardLength, true)
}

test("FTMS display units convert treadmill speed, distance, and elevation") {
    try expectEqual(FTMSDisplayUnits.metric.speed(fromKPH: 3.86), 3.86)
    try expectEqual(FTMSDisplayUnits.metric.distance(fromMeters: 2382), 2.382)
    try expectEqual(FTMSDisplayUnits.metric.elevation(fromMeters: 17.4), 17.4)
    try expectEqual(abs(FTMSDisplayUnits.imperial.speed(fromKPH: 3.86)
                        - 3.86 / 1.609344) < 0.000001, true)
    try expectEqual(abs(FTMSDisplayUnits.imperial.distance(fromMeters: 2382)
                        - 2382 / 1609.344) < 0.000001, true)
    try expectEqual(abs(FTMSDisplayUnits.imperial.elevation(fromMeters: 17.4)
                        - 17.4 * 3.280839895) < 0.000001, true)
    try expectEqual(FTMSDisplayUnits.imperial.speedSymbol, "mph")
    try expectEqual(FTMSDisplayUnits.imperial.distanceSymbol, "mi")
    try expectEqual(FTMSDisplayUnits.imperial.elevationSymbol, "ft")
}

test("machine interaction timeline shows analytics-only attempts") {
    let machine = UUID()
    let otherMachine = UUID()
    let start = d(2026, 12, 2, 9)
    let analytics = [
        AnalyticsRecord(timestamp: start, eventName: "ftms_capture_tapped",
                        payload: ["machine_id": machine.uuidString]),
        AnalyticsRecord(timestamp: start.addingTimeInterval(1), eventName: "ftms_capture_immediate_result",
                        payload: ["machine_id": machine.uuidString, "event": "capture_rejected_inspection_busy"]),
        AnalyticsRecord(timestamp: start, eventName: "ftms_capture_tapped",
                        payload: ["machine_id": otherMachine.uuidString])
    ]
    let timeline = FTMSInteractionLog.entries(machineID: machine, analytics: analytics, captures: [])
    try expectEqual(timeline.map(\.event), ["ftms_capture_immediate_result", "ftms_capture_tapped"])
    try expectEqual(timeline.first?.details["event"], "capture_rejected_inspection_busy")
    try expectEqual(timeline.first?.source, .app)
}

test("support JSON includes workout evidence without private identifiers or raw data") {
    let visitID = UUID()
    let machineID = UUID()
    let start = d(2026, 12, 2, 9)
    let visit = VisitSnapshot(id: visitID, gymId: UUID(), checkInTime: start,
                              checkOutTime: start.addingTimeInterval(3600), streakDay: 2)
    let activity = ZoneEventSnapshot(id: UUID(), visitId: visitID, zoneId: UUID(),
                                     activityTypeRaw: "inclineWalk", startTime: start,
                                     endTime: start.addingTimeInterval(1800), confidence: 0.9,
                                     sourceRaw: "manual")
    var learned = LearnSession(visitID: visitID, startedAt: start)
    learned.samples = [LearnSample(time: start, steps: 50, latitude: 38.123456,
                                   longitude: -77.123456, horizontalAccuracy: 5,
                                   locationAgeSeconds: 0)]
    let report = SupportDiagnosticReport.build(
        analytics: [AnalyticsRecord(timestamp: start, eventName: "ftms_capture_immediate_result",
                                    payload: ["machine_id": machineID.uuidString,
                                              "event": "capture_rejected_inspection_busy",
                                              "membership_id": "SECRET-CARD-CODE"])],
        visits: [visit], activities: [activity],
        ftms: [FTMSCaptureRecord(machineID: machineID, time: start, event: "capture_failed",
                                 characteristic: "2ACD", detail: "private machine serial",
                                 valueHex: "DEADBEEF")],
        learnSessions: [learned], from: nil, generatedAt: start, appVersion: "1.0")
    let text = String(decoding: try report.encodedJSON(), as: UTF8.self)
    try expect(text.contains("ftms_capture_immediate_result"))
    try expect(text.contains("capture_failed"))
    try expect(text.contains("inclineWalk"))
    try expect(text.contains("machine-1"))
    try expect(!text.contains(machineID.uuidString))
    try expect(!text.contains(visitID.uuidString))
    try expect(!text.contains("SECRET-CARD-CODE"))
    try expect(!text.contains("38.123456"))
    try expect(!text.contains("DEADBEEF"))
    try expect(!text.contains("private machine serial"))
}

test("saved FTMS interactions remain grouped and ordered without a nearby signal") {
    let first = UUID()
    let second = UUID()
    let analyticsOnly = UUID()
    let early = d(2026, 12, 1, 9)
    let late = d(2026, 12, 1, 10)
    let records = [
        FTMSCaptureRecord(machineID: first, time: early, event: "capture_button_tapped"),
        FTMSCaptureRecord(machineID: first, time: early.addingTimeInterval(2), event: "advertisement",
                          detail: "name=Woodway; RSSI=-55; iPhoneBluetoothID=local"),
        FTMSCaptureRecord(machineID: second, time: late, event: "capture_button_tapped")
    ]
    let summaries = FTMSCaptureReview.summaries(records, interactionEvents: [
        FTMSInteractionEvent(machineID: analyticsOnly, time: late.addingTimeInterval(5))
    ])
    try expectEqual(summaries.map(\.id), [analyticsOnly, second, first])
    try expectEqual(summaries.first(where: { $0.id == analyticsOnly })?.recordCount, 0)
    try expectEqual(summaries.first(where: { $0.id == first })?.displayName, "Woodway")
    try expectEqual(summaries.first(where: { $0.id == first })?.recordCount, 2)
}

test("saved capture summary keeps the advertised machine name without a live scan") {
    let machine = UUID()
    let record = FTMSCaptureRecord(machineID: machine, event: "advertisement",
                                   detail: "name=Woodway4392; RSSI=-62; iPhoneBluetoothID=\(machine.uuidString)")
    let summary = FTMSCaptureReview.summaries([record]).first
    try expectEqual(summary?.displayName, "Woodway4392")
}

test("FTMS capture review separates pending, subscribed silent, and live data") {
    let machine = UUID()
    let tapped = FTMSCaptureRecord(machineID: machine, event: "capture_button_tapped")
    let started = FTMSCaptureRecord(machineID: machine, event: "capture_started")
    let subscribed = FTMSCaptureRecord(machineID: machine, event: "subscribed", characteristic: "2ACD")
    let value = FTMSCaptureRecord(machineID: machine, event: "value", characteristic: "2ACD", valueHex: "0102")
    let failed = FTMSCaptureRecord(machineID: machine, event: "capture_failed", detail: "connection_failed")
    let subscriptionFailed = FTMSCaptureRecord(machineID: machine, event: "subscription_failed", characteristic: "2ACD")
    try expectEqual(FTMSCaptureReview.outcome([tapped]), .connectionPending)
    try expectEqual(FTMSCaptureReview.outcome([tapped, failed]), .captureFailed)
    try expectEqual(FTMSCaptureReview.outcome([tapped, started, subscriptionFailed]), .subscriptionFailed)
    try expectEqual(FTMSCaptureReview.outcome([tapped, started, subscribed]), .subscribedNoWorkoutData)
    try expectEqual(FTMSCaptureReview.outcome([tapped, started, subscribed, value]), .workoutDataReceived)
}

test("machine grid assigns each discovered device to only one block") {
    let first = UUID()
    let second = UUID()
    var layout = MachineGridLayout(rows: 2, columns: 2)
    try expectEqual(layout.slotNumbers, [1, 2, 3, 4])
    layout.assign(first, to: 1)
    layout.assign(first, to: 3)
    try expectEqual(layout.machineID(at: 1), nil)
    try expectEqual(layout.machineID(at: 3), first)
    layout.assign(second, to: 3)
    try expectEqual(layout.machineID(at: 3), second)
    try expectEqual(layout.slot(for: first), nil)
}

test("machine grid survives local save and reload") {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = MachineGridStore(url: directory.appending(path: "grid.json"))
    let machine = UUID()
    var layout = MachineGridLayout(rows: 3, columns: 2)
    layout.assign(machine, to: 5)
    try store.save(layout)
    try expectEqual(store.load(), layout)
}

test("FTMS capture tap is recorded before Bluetooth or capture file work") {
    let machineID = UUID()
    let analytics = InMemoryAnalyticsBuffer()
    FTMSCaptureDiagnostics.recordTap(machineID: machineID, in: analytics)
    try expectEqual(analytics.records.count, 1)
    try expectEqual(analytics.records.first?.eventName, "ftms_capture_tapped")
    try expectEqual(analytics.records.first?.payload["machine_id"], machineID.uuidString)
}

test("live FTMS feed follows the current machine and keeps the latest records") {
    let first = UUID()
    let second = UUID()
    var feed = FTMSLiveFeed()
    feed.begin(machineID: first)
    for index in 0..<105 {
        feed.append(FTMSCaptureRecord(machineID: first, event: "value", detail: "\(index)"))
    }
    try expectEqual(feed.records.count, 100)
    try expectEqual(feed.records.first?.detail, "5")
    feed.begin(machineID: second)
    try expect(feed.records.isEmpty)
    feed.append(FTMSCaptureRecord(machineID: first, event: "late"))
    try expect(feed.records.isEmpty)
}

test("FTMS data characteristics classify known machine types") {
    try expectEqual(FTMSMachineKind.classify(["2ACD"]), .treadmill)
    try expectEqual(FTMSMachineKind.classify(["2AD2"]), .indoorBike)
    try expectEqual(FTMSMachineKind.classify(["2AD1"]), .rower)
    try expectEqual(FTMSMachineKind.classify(["2ACC"]), .other)
}

test("FTMS feature flags report the measurements a treadmill advertises") {
    let flags = Data([0b0000_1101, 0b0001_0100, 0, 0, 0, 0, 0, 0])
    let features = FTMSFeatures(data: flags)
    try expectEqual(features?.measurements, ["Average speed", "Total distance", "Inclination", "Heart rate", "Elapsed time"])
    try expectEqual(features?.rawMachineFlags, 0x140D)
}

test("FTMS feature flags reject incomplete values") {
    try expectEqual(FTMSFeatures(data: Data([1, 0, 0])), nil)
}

test("FTMS capture stores raw records separately for each machine") {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FTMSCaptureStore(url: directory.appending(path: "capture.jsonl"))
    let first = UUID()
    let second = UUID()
    try store.append(FTMSCaptureRecord(machineID: first, event: "value",
                                       characteristic: "2ACD", valueHex: "010203"))
    try store.append(FTMSCaptureRecord(machineID: second, event: "value",
                                       characteristic: "2AD2", valueHex: "A0B0"))
    try expectEqual(store.load(machineID: first).map(\.valueHex), ["010203"])
    try expectEqual(store.load(machineID: second).map(\.valueHex), ["A0B0"])
    try expectEqual(store.loadAll().count, 2)
}

test("FTMS capture keeps a failed connection attempt for later diagnosis") {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FTMSCaptureStore(url: directory.appending(path: "capture.jsonl"))
    let machine = UUID()
    try store.append(FTMSCaptureRecord(machineID: machine, event: "capture_requested"))
    try store.append(FTMSCaptureRecord(machineID: machine, event: "capture_failed",
                                       detail: "Stage: connection_failed; CBErrorDomain code 6"))
    let restored = try store.load(machineID: machine)
    try expectEqual(restored.map(\.event), ["capture_requested", "capture_failed"])
    try expectEqual(restored.last?.detail, "Stage: connection_failed; CBErrorDomain code 6")
}

test("FTMS capture reports corrupt saved lines instead of silently discarding them") {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let store = FTMSCaptureStore(url: directory.appending(path: "capture.jsonl"))
    try Data("not-json\n".utf8).write(to: store.url)
    var didThrow = false
    do { _ = try store.loadAll() } catch { didThrow = true }
    try expectEqual(didThrow, true)
}

test("NFC text is trimmed and invalid payload is rejected") {
    try expectEqual(MachineIdentity.normalizedNFC("  gym://machine/42  "), "gym://machine/42")
    try expectEqual(MachineIdentity.normalizedNFC("\n"), nil)
    try expectEqual(MachineIdentity.normalizedNFC(String(repeating: "x", count: 300)), nil)
}

test("machine associations persist and duplicate identities remain selectable") {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = MachineAssociationStore(url: directory.appending(path: "machines.json"))
    let identity = MachineIdentity.nfc("gym://machine/42")
    let links = [MachineAssociation(positionID: UUID(), identity: identity),
                 MachineAssociation(positionID: UUID(), identity: identity)]
    try store.save(links)
    try expectEqual(store.load(), links)
    try expectEqual(store.load().filter { $0.identity == identity }.count, 2)
}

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
