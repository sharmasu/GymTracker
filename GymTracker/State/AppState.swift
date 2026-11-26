//
//  AppState.swift
//  GymTracker
//
//  The ONE place VisitState changes. Views call intents on AppState; AppState
//  decides via the pure transition table and persists through SwiftData.
//
//  Layout of this file:
//    1. Pure core (Linux-testable): TransitionDecision, VisitStateMachine,
//       VisitSessionCore, StreakCalculator (one monthly freeze),
//       StaleSession (3 h nudge), NotificationTiming.
//    2. Apple-only: the @Observable AppState class, local notifications,
//       optional HealthKit write, and the Siri "check in" App Intent.
//
//  Transition table (spec §2.3):
//    confirmed inside + opt-in + app opened -> pending 10-minute check-in
//    exit  + open visit     -> check-out (+ reveal)
//    exit  + no open visit  -> silently ignore (phantom guard)
//    entry + open visit     -> no-op (already in)
//  Compass heading is logged for debugging only and never changes a decision.
//

import Foundation

// MARK: - Pure core

enum TransitionDecision: String, Equatable, Sendable {
    case checkIn
    case checkOut
    case ignoredPhantomExit
    case noOpAlreadyCheckedIn
}

enum VisitStateMachine {
    /// The whole transition table. Note: no heading parameter on purpose.
    static func decide(_ event: RegionEvent, hasOpenVisit: Bool) -> TransitionDecision {
        switch (event, hasOpenVisit) {
        case (.entered, false): return .checkIn
        case (.exited, true):   return .checkOut
        case (.exited, false):  return .ignoredPhantomExit
        case (.entered, true):  return .noOpAlreadyCheckedIn
        }
    }
}

struct TransitionResult: Equatable, Sendable {
    var decision: TransitionDecision
    var opened: VisitSnapshot?
    var closed: VisitSnapshot?
    /// Heading recorded alongside the event for debugging (never decides).
    var debugHeading: HeadingSample?
}

/// Framework-free session state. AppState owns exactly one of these and is
/// the only caller of its mutating methods.
struct VisitSessionCore: Equatable, Sendable {
    private(set) var state: VisitState = .checkedOut
    private(set) var openVisit: VisitSnapshot?

    init() {}

    /// Phone-dies recovery: re-adopt an open visit found in the store on launch.
    mutating func restore(openVisit visit: VisitSnapshot?) {
        guard let visit, visit.isOpen else {
            openVisit = nil; state = .checkedOut; return
        }
        openVisit = visit; state = .checkedIn
    }

    /// Geofence event. `heading` is accepted only so it can be logged with
    /// the result; it has no influence on the decision.
    @discardableResult
    mutating func handle(_ event: RegionEvent, gymId: UUID, now: Date, streakDay: Int,
                         heading: HeadingSample? = nil) -> TransitionResult {
        let decision = VisitStateMachine.decide(event, hasOpenVisit: openVisit != nil)
        var result = TransitionResult(decision: decision, debugHeading: heading)
        switch decision {
        case .checkIn:
            result.opened = open(gymId: gymId, now: now, streakDay: streakDay)
        case .checkOut:
            result.closed = close(now: now)
        case .ignoredPhantomExit, .noOpAlreadyCheckedIn:
            break
        }
        return result
    }

    /// Manual button / Siri. Same guards as the geofence path.
    @discardableResult
    mutating func manualCheckIn(gymId: UUID, now: Date, streakDay: Int) -> VisitSnapshot? {
        guard openVisit == nil else { return nil }
        return open(gymId: gymId, now: now, streakDay: streakDay)
    }

    @discardableResult
    mutating func manualCheckOut(now: Date) -> VisitSnapshot? {
        guard openVisit != nil else { return nil }
        return close(now: now)
    }

    private mutating func open(gymId: UUID, now: Date, streakDay: Int) -> VisitSnapshot {
        let v = VisitSnapshot(gymId: gymId, checkInTime: now, streakDay: streakDay)
        openVisit = v
        state = .checkedIn
        return v
    }

    private mutating func close(now: Date) -> VisitSnapshot? {
        guard var v = openVisit else { return nil }
        v.checkOutTime = max(now, v.checkInTime)
        openVisit = nil
        state = .checkedOut
        return v
    }
}

/// A foreground gym visit becomes eligible for automatic check-in ten minutes
/// after the app first confirms the phone is inside the saved gym region.
struct DelayedCheckIn: Equatable, Sendable {
    static let interval: TimeInterval = 10 * 60
    private(set) var startedAt: Date?

    var deadline: Date? { startedAt?.addingTimeInterval(Self.interval) }

    mutating func start(at date: Date) {
        if startedAt == nil { startedAt = date }
    }

    mutating func cancel() { startedAt = nil }

    func eligibleStart(at date: Date) -> Date? {
        guard let startedAt, date >= startedAt.addingTimeInterval(Self.interval) else { return nil }
        return startedAt
    }
}

/// Streak = consecutive calendar days with at least one visit.
/// FR-S1: ONE freeze per calendar month bridges a single missed day; a second
/// missed day in the same month ends the streak. Today without a visit does
/// not count as a miss (the day isn't over). Mirror, not guilt engine.
struct StreakResult: Equatable, Sendable {
    var count: Int                 // visit days in the current run
    var frozenDays: [Date]         // start-of-day dates bridged by a freeze
    var freezeUsedThisMonth: Bool  // for the ❄︎ indicator
    var freezeAvailableThisMonth: Bool { !freezeUsedThisMonth }
}

enum StreakCalculator {
    static let freezesPerMonth = 1

    static func compute(visitDates: [Date], today: Date, calendar: Calendar) -> StreakResult {
        let todayStart = calendar.startOfDay(for: today)
        let days = Set(visitDates.map { calendar.startOfDay(for: $0) }.filter { $0 <= todayStart })
        guard let earliest = days.min() else {
            return StreakResult(count: 0, frozenDays: [], freezeUsedThisMonth: false)
        }

        var cursor = days.contains(todayStart) ? todayStart : dayBefore(todayStart, calendar)
        var count = 0
        var frozen: [Date] = []
        var freezesUsed: [String: Int] = [:]   // "yyyy-MM" -> count

        while cursor >= earliest {
            if days.contains(cursor) {
                count += 1
            } else {
                let key = monthKey(cursor, calendar)
                if freezesUsed[key, default: 0] < freezesPerMonth {
                    freezesUsed[key, default: 0] += 1
                    frozen.append(cursor)
                } else {
                    break
                }
            }
            cursor = dayBefore(cursor, calendar)
        }

        // A freeze spent on a gap that no visit precedes doesn't count (the run
        // ended there anyway) — drop trailing freezes older than the oldest counted day.
        if count == 0 { frozen = [] }
        let thisMonth = monthKey(todayStart, calendar)
        let usedThisMonth = frozen.contains { monthKey($0, calendar) == thisMonth }
        return StreakResult(count: count, frozenDays: frozen, freezeUsedThisMonth: usedThisMonth)
    }

    /// Streak value to stamp on a visit being opened at `now`.
    static func streakDayForNewCheckIn(existing: [Date], now: Date, calendar: Calendar) -> Int {
        compute(visitDates: existing + [now], today: now, calendar: calendar).count
    }

    private static func dayBefore(_ d: Date, _ calendar: Calendar) -> Date {
        calendar.date(byAdding: .day, value: -1, to: d) ?? d.addingTimeInterval(-86_400)
    }

    private static func monthKey(_ d: Date, _ calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month], from: d)
        return "\(c.year ?? 0)-\(c.month ?? 0)"
    }
}

/// "Still inside after 3 hours?" nudge.
enum StaleSession {
    static let threshold: TimeInterval = 3 * 3600

    static func isStale(checkIn: Date, now: Date, threshold: TimeInterval = threshold) -> Bool {
        now.timeIntervalSince(checkIn) >= threshold
    }

    static func nudgeDate(checkIn: Date, threshold: TimeInterval = threshold) -> Date {
        checkIn.addingTimeInterval(threshold)
    }
}

/// FR-S3: match notification timing to the user's own gym window.
enum NotificationTiming {
    static let defaultHour = 18

    /// Median check-in hour, or 18:00 with no history.
    static func preferredHour(checkIns: [Date], calendar: Calendar) -> Int {
        let hours = checkIns.map { calendar.component(.hour, from: $0) }.sorted()
        guard !hours.isEmpty else { return defaultHour }
        return hours[hours.count / 2]
    }

    /// Next Sunday at `hour` strictly after `now`.
    static func nextWeeklySummary(after now: Date, hour: Int, calendar: Calendar) -> Date? {
        var c = DateComponents()
        c.weekday = 1; c.hour = hour; c.minute = 0; c.second = 0
        return calendar.nextDate(after: now, matching: c, matchingPolicy: .nextTime)
    }

    /// No guilt copy, even for an empty week (FR-S9).
    static func weeklySummaryText(visits: Int, totalSeconds: TimeInterval) -> String {
        guard visits > 0 else { return "New week, fresh start. Your gym pin is ready when you are." }
        return "This week: \(visits) visit\(visits == 1 ? "" : "s"), \(DurationMath.shortString(totalSeconds)) total."
    }
}

// MARK: - Apple implementation

#if (canImport(SwiftData) || GT_FORCE_APPLE) && !GT_PURE_TESTS
import SwiftData
import Observation
import UserNotifications
import CoreLocation

enum VisitCorrectionError: LocalizedError {
    case visitNotFound
    case invalidTimeOrder
    case cannotReopen

    var errorDescription: String? {
        switch self {
        case .visitNotFound: return "This visit could not be found."
        case .invalidTimeOrder: return "Check-out must be after check-in."
        case .cannotReopen: return "A completed visit must keep a check-out time."
        }
    }
}

@MainActor
@Observable
final class AppState {

    /// Used by the Siri App Intent, which runs outside the view hierarchy.
    static weak var shared: AppState?

    // Observable state (read-only to views)
    private(set) var core = VisitSessionCore()
    private(set) var openVisit: Visit?
    private(set) var gym: Gym?
    private(set) var membershipCards: [MembershipCard] = []
    var selectedMembershipCardID: UUID?
    private(set) var authState: LocationAuthState = .notDetermined
    private(set) var lastActivityGuess: ActivityGuess?
    var pendingReveal: Reveal?
    var showBarcode = false
    var persistenceError: String?
    private(set) var autoCheckInDeadline: Date?
    /// Automatic check-in is opt-in; existing installations start in manual mode.
    var autoCheckInEnabled: Bool {
        get { access(keyPath: \.autoCheckInEnabled); return UserDefaults.standard.bool(forKey: Keys.autoCheckIn) }
        set {
            withMutation(keyPath: \.autoCheckInEnabled) {
                UserDefaults.standard.set(newValue, forKey: Keys.autoCheckIn)
            }
            cancelPendingAutoCheckIn()
            if newValue && appIsActive { location.refreshRegionState() }
        }
    }
    /// User chose to continue without Always permission (manual check-out only).
    /// Persisted in UserDefaults; access/withMutation keep it observable.
    var manualModeAccepted: Bool {
        get { access(keyPath: \.manualModeAccepted); return UserDefaults.standard.bool(forKey: Keys.manualMode) }
        set { withMutation(keyPath: \.manualModeAccepted) { UserDefaults.standard.set(newValue, forKey: Keys.manualMode) } }
    }
    /// Opt-in Apple Health workout write.
    var healthWriteEnabled: Bool {
        get { access(keyPath: \.healthWriteEnabled); return UserDefaults.standard.bool(forKey: Keys.healthWrite) }
        set { withMutation(keyPath: \.healthWriteEnabled) { UserDefaults.standard.set(newValue, forKey: Keys.healthWrite) } }
    }

    var visitState: VisitState { core.state }

    var displayedMembershipCard: MembershipCard? {
        membershipCards.first { $0.id == selectedMembershipCardID }
            ?? membershipCards.first { $0.isDefault }
            ?? membershipCards.first
    }

    @ObservationIgnored private let context: ModelContext
    @ObservationIgnored private let location: LocationService
    @ObservationIgnored private let inference: ActivityInferenceService
    @ObservationIgnored private let analytics: AnalyticsService
    @ObservationIgnored private let sync: SyncProvider
    @ObservationIgnored private let calendar: Calendar
    @ObservationIgnored private let clock: () -> Date
    @ObservationIgnored private var lastHeading: HeadingSample?
    @ObservationIgnored private var appIsActive = false
    @ObservationIgnored private var delayedCheckIn = DelayedCheckIn()
    @ObservationIgnored private var autoCheckInTask: Task<Void, Never>?

    private enum Keys {
        static let manualMode = "manualModeAccepted"
        static let healthWrite = "healthWriteEnabled"
        static let autoCheckIn = "autoCheckInEnabled"
        static let staleNudgeId = "stale-session-nudge"
        static let weeklyId = "weekly-summary"
        static let barcodeReminderId = "gym-barcode-reminder"
    }

    init(context: ModelContext,
         location: LocationService,
         inference: ActivityInferenceService,
         analytics: AnalyticsService,
         sync: SyncProvider = NoOpSyncProvider(),
         calendar: Calendar = .current,
         clock: @escaping () -> Date = Date.init) {
        self.context = context
        self.location = location
        self.inference = inference
        self.analytics = analytics
        self.sync = sync
        self.calendar = calendar
        self.clock = clock
        self.authState = location.authState

        gym = fetchGym()
        if let gym {
            refreshMembershipCards(for: gym.id)
            migrateLegacyMembership(for: gym.id)
        }
        restoreOpenVisit()
        bindLocation()
        if let gym { location.startMonitoring(gym: gym) }
        AppState.shared = self
    }

    // MARK: Location wiring

    private func bindLocation() {
        location.onRegionEvent = { [weak self] event in self?.handle(event) }
        location.onRegionState = { [weak self] inside in self?.handleGymRegionState(inside: inside) }
        location.onHeading = { [weak self] sample in
            // DEBUG ONLY — recorded, never used to decide.
            self?.lastHeading = sample
            self?.analytics.log("heading_debug", ["deg": String(format: "%.0f", sample.degrees),
                                                  "acc": String(format: "%.0f", sample.accuracy)])
        }
        location.onAuthorizationChange = { [weak self] state in
            guard let self else { return }
            self.authState = state
            if state.allowsBackgroundGeofencing, let gym = self.gym { self.location.startMonitoring(gym: gym) }
        }
    }

    // MARK: Transition intents (the only paths that change VisitState)

    func setAppActive(_ active: Bool) {
        appIsActive = active
        if active && autoCheckInEnabled && openVisit == nil {
            location.refreshRegionState()
        }
    }

    private func handleGymRegionState(inside: Bool) {
        guard inside else {
            cancelPendingAutoCheckIn()
            return
        }
        guard autoCheckInEnabled, openVisit == nil,
              appIsActive || delayedCheckIn.startedAt != nil else { return }
        let now = clock()
        delayedCheckIn.start(at: now)
        autoCheckInDeadline = delayedCheckIn.deadline
        if let startedAt = delayedCheckIn.eligibleStart(at: now) {
            checkIn(at: startedAt, source: "auto_delay")
            return
        }
        guard autoCheckInTask == nil, let deadline = delayedCheckIn.deadline else { return }
        autoCheckInTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: UInt64(max(0, deadline.timeIntervalSince(now)) * 1_000_000_000))
            } catch { return }
            self?.autoCheckInTask = nil
            self?.location.refreshRegionState()
        }
    }

    private func cancelPendingAutoCheckIn() {
        delayedCheckIn.cancel()
        autoCheckInDeadline = nil
        autoCheckInTask?.cancel()
        autoCheckInTask = nil
    }

    func handle(_ event: RegionEvent) {
        guard let gym else { return }
        if event == .entered {
            // Arrival is only a candidate. The foreground timer starts after
            // Core Location confirms the phone is inside the saved region.
            if appIsActive && autoCheckInEnabled && openVisit == nil {
                location.refreshRegionState()
            }
            return
        }
        cancelPendingAutoCheckIn()
        let now = clock()
        let result = core.handle(event, gymId: gym.id, now: now,
                                 streakDay: streakDayForNewVisit(now: now), heading: lastHeading)
        switch result.decision {
        case .checkIn:
            if let opened = result.opened { persistOpened(opened, source: "geofence") }
        case .checkOut:
            if let closed = result.closed { persistClosed(closed, source: "geofence") }
        case .ignoredPhantomExit:
            analytics.log("phantom_exit_ignored", headingPayload())
        case .noOpAlreadyCheckedIn:
            analytics.log("entry_while_open_noop", [:])
        }
    }

    func checkIn(source: String = "manual") {
        checkIn(at: clock(), source: source)
    }

    private func checkIn(at date: Date, source: String) {
        guard let gym else { return }
        guard let opened = core.manualCheckIn(gymId: gym.id, now: date,
                                              streakDay: streakDayForNewVisit(now: date)) else { return }
        cancelPendingAutoCheckIn()
        persistOpened(opened, source: source)
    }

    func checkOut(source: String = "manual") {
        guard let closed = core.manualCheckOut(now: clock()) else { return }
        persistClosed(closed, source: source)
    }

    /// Phone-dies recovery: adopt the newest open visit in the store.
    func restoreOpenVisit() {
        var descriptor = FetchDescriptor<Visit>(
            predicate: #Predicate<Visit> { $0.checkOutTime == nil },
            sortBy: [SortDescriptor(\.checkInTime, order: .reverse)])
        descriptor.fetchLimit = 1
        do {
            let found = try context.fetch(descriptor).first
            openVisit = found
            core.restore(openVisit: found?.snapshot)
            if let found { analytics.log("open_visit_restored", ["id": found.id.uuidString]) }
        } catch {
            persistenceError = "Could not read saved visits: \(error.localizedDescription)"
        }
    }

    // MARK: Persistence

    private func persistOpened(_ snap: VisitSnapshot, source: String) {
        let visit = Visit(id: snap.id, gymId: snap.gymId, checkInTime: snap.checkInTime,
                          streakDay: snap.streakDay, checkInSource: source)
        context.insert(visit)
        do {
            try context.save()
        } catch {
            context.rollback()
            core.restore(openVisit: nil)
            persistenceError = "Check-in was not saved: \(error.localizedDescription)"
            return
        }
        openVisit = visit
        analytics.log("check_in", ["source": source, "streak": "\(snap.streakDay)"])
        scheduleStaleNudge(checkIn: snap.checkInTime)
        Task { [weak self, inference] in
            let guess = await inference.currentGuess()   // CoreMotion broad category
            self?.lastActivityGuess = guess
        }
    }

    private func persistClosed(_ snap: VisitSnapshot, source: String) {
        guard let visit = openVisit, visit.id == snap.id else {
            restoreOpenVisit(); return
        }
        let previous = visit.snapshot
        visit.checkOutTime = snap.checkOutTime
        visit.checkOutSource = source
        do {
            try context.save()
        } catch {
            context.rollback()
            core.restore(openVisit: previous)
            persistenceError = "Check-out was not saved: \(error.localizedDescription)"
            return
        }
        openVisit = nil
        cancelStaleNudge()

        let history = allVisitSnapshots()
        let streak = currentStreak()
        pendingReveal = Reveal.compute(for: visit.snapshot, history: history,
                                       streak: streak.count, calendar: calendar)
        analytics.log("check_out", ["source": source,
                                    "minutes": "\(Int((visit.duration ?? 0) / 60))"])
        scheduleWeeklySummary()
        if healthWriteEnabled, let end = visit.checkOutTime {
            let start = visit.checkInTime
            Task { await HealthWriter.saveWorkout(start: start, end: end) }
        }
        Task { [sync] in try? await sync.push() }   // no-op in MVP
    }

    // MARK: Visit corrections

    func updateVisit(id: UUID, checkIn: Date, checkOut: Date?) throws {
        let descriptor = FetchDescriptor<Visit>(predicate: #Predicate { $0.id == id })
        guard let visit = try context.fetch(descriptor).first else {
            throw VisitCorrectionError.visitNotFound
        }
        guard visit.checkOutTime == nil || checkOut != nil else {
            throw VisitCorrectionError.cannotReopen
        }
        guard checkOut.map({ $0 > checkIn }) ?? true else {
            throw VisitCorrectionError.invalidTimeOrder
        }
        guard visit.checkInTime != checkIn || visit.checkOutTime != checkOut else { return }

        do {
            visit.checkInTime = checkIn
            if visit.checkOutTime == nil && checkOut != nil {
                visit.checkOutSource = "manual_correction"
            }
            visit.checkOutTime = checkOut
            try recalculateStreakDays()
            try context.save()
        } catch {
            context.rollback()
            throw error
        }

        if pendingReveal?.visitId == id { pendingReveal = nil }
        refreshOpenSessionAfterCorrection()
        scheduleWeeklySummary()
        analytics.log("visit_edited", ["id": id.uuidString])
    }

    func deleteVisit(id: UUID) throws {
        let visitDescriptor = FetchDescriptor<Visit>(predicate: #Predicate { $0.id == id })
        guard let visit = try context.fetch(visitDescriptor).first else {
            throw VisitCorrectionError.visitNotFound
        }
        let eventDescriptor = FetchDescriptor<ZoneEvent>(predicate: #Predicate { $0.visitId == id })
        let relatedEvents = try context.fetch(eventDescriptor)

        do {
            for event in relatedEvents { context.delete(event) }
            context.delete(visit)
            try recalculateStreakDays(excluding: id)
            try context.save()
        } catch {
            context.rollback()
            throw error
        }

        if pendingReveal?.visitId == id { pendingReveal = nil }
        refreshOpenSessionAfterCorrection()
        scheduleWeeklySummary()
        analytics.log("visit_deleted", ["id": id.uuidString,
                                        "zone_events": "\(relatedEvents.count)"])
    }

    private func recalculateStreakDays(excluding excludedID: UUID? = nil) throws {
        let visits = try context.fetch(FetchDescriptor<Visit>())
            .filter { $0.id != excludedID }
            .sorted {
                $0.checkInTime == $1.checkInTime ? $0.id.uuidString < $1.id.uuidString
                                                : $0.checkInTime < $1.checkInTime
            }
        var priorDates: [Date] = []
        for visit in visits {
            visit.streakDay = StreakCalculator.streakDayForNewCheckIn(
                existing: priorDates, now: visit.checkInTime, calendar: calendar)
            priorDates.append(visit.checkInTime)
        }
    }

    private func refreshOpenSessionAfterCorrection() {
        let priorOpenID = openVisit?.id
        var descriptor = FetchDescriptor<Visit>(
            predicate: #Predicate { $0.checkOutTime == nil },
            sortBy: [SortDescriptor(\.checkInTime, order: .reverse)])
        descriptor.fetchLimit = 1
        let found = try? context.fetch(descriptor).first
        openVisit = found
        core.restore(openVisit: found?.snapshot)
        if found?.id != priorOpenID { lastActivityGuess = nil }
        cancelStaleNudge()
        if let found { scheduleStaleNudge(checkIn: found.checkInTime) }
    }

    // MARK: Membership cards

    func selectMembershipCard(_ card: MembershipCard) {
        guard card.gymID == gym?.id else { return }
        selectedMembershipCardID = card.id
    }

    @discardableResult
    func addMembershipCard(label: String, membershipID: String?, symbology: String?,
                           imageData: Data?, source: String) -> Bool {
        guard let gym else {
            persistenceError = "Save your gym before adding a membership card."
            return false
        }
        let value = membershipID?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (value?.isEmpty == false) || imageData != nil else {
            persistenceError = "Enter a membership ID or choose a card image."
            return false
        }
        let cleanLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let card = MembershipCard(gymID: gym.id,
                                  label: cleanLabel.isEmpty ? "Membership card" : cleanLabel,
                                  membershipID: value?.isEmpty == true ? nil : value,
                                  barcodeSymbology: symbology,
                                  imageData: imageData,
                                  isDefault: membershipCards.isEmpty,
                                  source: source)
        context.insert(card)
        do {
            try context.save()
            refreshMembershipCards(for: gym.id)
            selectedMembershipCardID = card.id
            return true
        } catch {
            context.rollback()
            persistenceError = "Could not save the membership card: \(error.localizedDescription)"
            refreshMembershipCards(for: gym.id)
            return false
        }
    }

    @discardableResult
    func updateMembershipCard(_ card: MembershipCard, label: String, membershipID: String?) -> Bool {
        guard card.gymID == gym?.id else { return false }
        let oldLabel = card.label
        let oldID = card.membershipID
        let cleanLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanID = membershipID?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (cleanID?.isEmpty == false) || card.imageData != nil else {
            persistenceError = "A card needs a membership ID or an image."
            return false
        }
        card.label = cleanLabel.isEmpty ? "Membership card" : cleanLabel
        card.membershipID = cleanID?.isEmpty == true ? nil : cleanID
        do {
            try context.save()
            return true
        } catch {
            card.label = oldLabel
            card.membershipID = oldID
            context.rollback()
            persistenceError = "Could not update the membership card: \(error.localizedDescription)"
            return false
        }
    }

    @discardableResult
    func setDefaultMembershipCard(_ card: MembershipCard) -> Bool {
        guard card.gymID == gym?.id else { return false }
        for storedCard in membershipCards {
            storedCard.isDefault = storedCard.id == card.id
        }
        do {
            try context.save()
            selectedMembershipCardID = card.id
            return true
        } catch {
            context.rollback()
            persistenceError = "Could not change the default card: \(error.localizedDescription)"
            if let gym { refreshMembershipCards(for: gym.id) }
            return false
        }
    }

    @discardableResult
    func deleteMembershipCard(_ card: MembershipCard) -> Bool {
        guard card.gymID == gym?.id else { return false }
        let remaining = membershipCards.filter { $0.id != card.id }
        if card.isDefault, let replacement = remaining.first {
            replacement.isDefault = true
        }
        context.delete(card)
        do {
            try context.save()
            if let gym { refreshMembershipCards(for: gym.id) }
            if selectedMembershipCardID == card.id { selectedMembershipCardID = nil }
            return true
        } catch {
            context.rollback()
            persistenceError = "Could not delete the membership card: \(error.localizedDescription)"
            if let gym { refreshMembershipCards(for: gym.id) }
            return false
        }
    }

    private func refreshMembershipCards(for gymID: UUID) {
        do {
            membershipCards = try context.fetch(FetchDescriptor<MembershipCard>())
                .filter { $0.gymID == gymID }
                .sorted { $0.createdAt < $1.createdAt }
        } catch {
            membershipCards = []
            persistenceError = "Could not load membership cards: \(error.localizedDescription)"
        }
    }

    private func migrateLegacyMembership(for gymID: UUID) {
        let defaults = UserDefaults.standard
        let migrationKey = "legacyMembershipCardImported"
        guard !defaults.bool(forKey: migrationKey) else { return }
        let value = defaults.string(forKey: "membershipBarcode")?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !value.isEmpty else {
            defaults.set(true, forKey: migrationKey)
            return
        }
        if membershipCards.contains(where: { $0.membershipID == value && $0.source == "legacy" }) {
            defaults.set(true, forKey: migrationKey)
            defaults.removeObject(forKey: "membershipBarcode")
            return
        }
        let imported = MembershipCard(gymID: gymID, label: "Existing membership",
                                      membershipID: value, barcodeSymbology: "code128",
                                      imageData: nil, isDefault: membershipCards.isEmpty,
                                      source: "legacy")
        context.insert(imported)
        do {
            try context.save()
            defaults.set(true, forKey: migrationKey)
            defaults.removeObject(forKey: "membershipBarcode")
            refreshMembershipCards(for: gymID)
        } catch {
            context.rollback()
            persistenceError = "Could not import the existing membership number: \(error.localizedDescription)"
            refreshMembershipCards(for: gymID)
        }
    }

    // MARK: Gym configuration

    @discardableResult
    func saveGym(name: String, latitude: Double, longitude: Double, radiusMeters: Double) -> Bool {
        if let gym {
            gym.name = name
            gym.latitude = latitude
            gym.longitude = longitude
            gym.radiusMeters = Gym.clampRadius(radiusMeters)
        } else {
            let new = Gym(name: name, latitude: latitude, longitude: longitude, radiusMeters: radiusMeters)
            context.insert(new)
            gym = new
        }
        do {
            try context.save()
        } catch {
            context.rollback()
            gym = fetchGym()
            persistenceError = "Could not save the gym: \(error.localizedDescription)"
            return false
        }
        if let gym {
            refreshMembershipCards(for: gym.id)
            migrateLegacyMembership(for: gym.id)
            location.startMonitoring(gym: gym)
            scheduleBarcodeReminder(for: gym)
        }
        analytics.log("gym_configured", ["radius": "\(Int(Gym.clampRadius(radiusMeters)))"])
        return true
    }

    private func fetchGym() -> Gym? {
        var d = FetchDescriptor<Gym>()
        d.fetchLimit = 1
        return try? context.fetch(d).first
    }

    // MARK: Permissions

    func refreshAuthorization() {
        location.refreshAuthorization()
        authState = location.authState
    }

    func requestLocationPermission() {
        switch authState {
        case .notDetermined: location.requestWhenInUse()
        case .whileUsing:    location.requestAlways()
        default: break
        }
    }

    // MARK: Activity confirm / correct

    func confirmActivity(_ activity: ActivityType, source: ZoneEventSource, zoneId: UUID = UUID()) {
        guard let visit = openVisit else { return }
        let event = ZoneEvent(visitId: visit.id, zoneId: zoneId, activity: activity,
                              start: clock(), confidence: 1, source: source)
        context.insert(event)
        try? context.save()
        lastActivityGuess = ActivityGuess(activity: activity, confidence: 1)
        analytics.log("activity_confirmed", ["activity": activity.rawValue, "source": source.rawValue])
    }

    // MARK: Queries

    func allVisitSnapshots() -> [VisitSnapshot] {
        let d = FetchDescriptor<Visit>(sortBy: [SortDescriptor(\.checkInTime)])
        return ((try? context.fetch(d)) ?? []).map(\.snapshot)
    }

    func currentStreak() -> StreakResult {
        StreakCalculator.compute(visitDates: allVisitSnapshots().map(\.checkInTime),
                                 today: clock(), calendar: calendar)
    }

    var now: Date { clock() }

    private func streakDayForNewVisit(now: Date) -> Int {
        StreakCalculator.streakDayForNewCheckIn(existing: allVisitSnapshots().map(\.checkInTime),
                                                now: now, calendar: calendar)
    }

    private func headingPayload() -> [String: String] {
        guard let h = lastHeading else { return [:] }
        return ["heading_debug": String(format: "%.0f", h.degrees),
                "heading_acc": String(format: "%.0f", h.accuracy)]
    }

    // MARK: Local notifications (no guilt copy)

    func configureBarcodeReminder() {
        guard let gym else { return }
        scheduleBarcodeReminder(for: gym)
    }

    private func scheduleBarcodeReminder(for gym: Gym) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [Keys.barcodeReminderId])

        let region = CLCircularRegion(
            center: gym.coordinate,
            radius: 250,
            identifier: "barcode-\(gym.id.uuidString)"
        )
        region.notifyOnEntry = true
        region.notifyOnExit = false

        let content = UNMutableNotificationContent()
        content.title = "Near your gym"
        content.body = "Tap to show your membership barcode."
        content.sound = .default
        let trigger = UNLocationNotificationTrigger(region: region, repeats: true)
        let request = UNNotificationRequest(identifier: Keys.barcodeReminderId,
                                            content: content, trigger: trigger)
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            center.add(request)
        }
    }

    private func scheduleStaleNudge(checkIn: Date) {
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
        let content = UNMutableNotificationContent()
        content.title = "Still inside after 3 hours?"
        content.body = "Tap to check out if you've already left."
        let interval = max(1, StaleSession.nudgeDate(checkIn: checkIn).timeIntervalSince(clock()))
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: interval, repeats: false)
        center.add(UNNotificationRequest(identifier: Keys.staleNudgeId, content: content, trigger: trigger))
    }

    private func cancelStaleNudge() {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [Keys.staleNudgeId])
    }

    private func scheduleWeeklySummary() {
        let visits = allVisitSnapshots()
        let now = clock()
        let thisWeek = visits.filter { calendar.isDate($0.checkInTime, equalTo: now, toGranularity: .weekOfYear) }
        let hour = NotificationTiming.preferredHour(checkIns: visits.map(\.checkInTime), calendar: calendar)
        guard let fire = NotificationTiming.nextWeeklySummary(after: now, hour: hour, calendar: calendar) else { return }
        let content = UNMutableNotificationContent()
        content.title = "Your gym week"
        content.body = NotificationTiming.weeklySummaryText(
            visits: thisWeek.count, totalSeconds: thisWeek.compactMap(\.duration).reduce(0, +))
        let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: fire)
        let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: Keys.weeklyId, content: content, trigger: trigger))
    }
}

// MARK: Opt-in Apple Health write

#if canImport(HealthKit)
import HealthKit

enum HealthWriter {
    static let store = HKHealthStore()

    /// Requires the HealthKit capability and NSHealthUpdateUsageDescription.
    static func requestAuthorization() async -> Bool {
        guard HKHealthStore.isHealthDataAvailable() else { return false }
        do {
            try await store.requestAuthorization(toShare: [HKObjectType.workoutType()], read: [])
            return true
        } catch {
            return false
        }
    }

    static func saveWorkout(start: Date, end: Date) async {
        guard HKHealthStore.isHealthDataAvailable() else { return }
        let config = HKWorkoutConfiguration()
        config.activityType = .traditionalStrengthTraining
        config.locationType = .indoor
        let builder = HKWorkoutBuilder(healthStore: store, configuration: config, device: .local())
        do {
            try await builder.beginCollection(at: start)
            try await builder.endCollection(at: end)
            _ = try await builder.finishWorkout()
        } catch {
            // Opt-in nicety; failures are silent.
        }
    }
}
#else
enum HealthWriter {
    static func requestAuthorization() async -> Bool { false }
    static func saveWorkout(start: Date, end: Date) async {}
}
#endif

// MARK: Siri shortcut: "check in"

#if canImport(AppIntents)
import AppIntents

struct CheckInIntent: AppIntent {
    static let title: LocalizedStringResource = "Check In"
    static let openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let app = AppState.shared else {
            return .result(dialog: "Open GymTracker once to finish setup.")
        }
        guard app.visitState == .checkedOut else {
            return .result(dialog: "You're already checked in.")
        }
        app.checkIn(source: "siri")
        return .result(dialog: "Checked in. Have a good session.")
    }
}

struct GymTrackerShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: CheckInIntent(),
                    phrases: ["Check in with \(.applicationName)",
                              "\(.applicationName) check in"],
                    shortTitle: "Check In",
                    systemImageName: "figure.strengthtraining.traditional")
    }
}
#endif
#endif
