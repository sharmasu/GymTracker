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
//    confirmed inside + opt-in -> pending 5-minute check-in
//    exit + open visit -> pending 5-minute check-out (driving can accelerate)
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

/// An opted-in visit becomes eligible after the configured time inside.
struct DelayedCheckIn: Codable, Equatable, Sendable {
    private(set) var startedAt: Date?
    private(set) var interval: TimeInterval = 5 * 60

    var deadline: Date? { startedAt?.addingTimeInterval(interval) }

    mutating func start(at date: Date, delayMinutes: Int = 5) {
        if startedAt == nil {
            startedAt = date
            interval = TimeInterval(delayMinutes * 60)
        }
    }

    mutating func cancel() { startedAt = nil }

    func eligibleStart(at date: Date) -> Date? {
        guard let startedAt, date >= startedAt.addingTimeInterval(interval) else { return nil }
        return startedAt
    }
}

/// An open visit becomes eligible after a configured outside period with
/// high-confidence driving evidence. Region state alone cannot close a visit.
struct DelayedCheckOut: Codable, Equatable, Sendable {
    private(set) var visitID: UUID?
    private(set) var startedAt: Date?
    private(set) var interval: TimeInterval = 5 * 60

    var deadline: Date? { startedAt?.addingTimeInterval(interval) }

    mutating func start(visitID: UUID, at date: Date, delayMinutes: Int = 5) {
        guard self.visitID != visitID || startedAt == nil else { return }
        self.visitID = visitID
        startedAt = date
        interval = TimeInterval(delayMinutes * 60)
    }

    mutating func cancel() {
        visitID = nil
        startedAt = nil
    }

    func eligibleEnd(for visitID: UUID, at date: Date,
                     isOutside: Bool, isDriving: Bool) -> Date? {
        guard self.visitID == visitID, startedAt != nil, isOutside, isDriving else { return nil }
        guard let deadline, date >= deadline else { return nil }
        return date
    }
}

/// Boundary input is reduced against the persisted visit state before timers
/// or motion evidence can cause a visit transition.
enum AutomaticVisitAction: Equatable {
    case waitInside
    case waitOutside
    case cancelEntry
    case cancelExit

    static func decide(inside: Bool, hasOpenVisit: Bool,
                       autoCheckInEnabled: Bool, authorization: LocationAuthState,
                       appIsActive: Bool) -> Self {
        if hasOpenVisit { return inside ? .cancelExit : .waitOutside }
        if !inside { return .cancelEntry }
        let canReceiveLocation = authorization == .authorizedAlways
            || (authorization == .whileUsing && appIsActive)
        return autoCheckInEnabled && canReceiveLocation ? .waitInside : .cancelEntry
    }
}

enum BoundaryCountdown {
    static func remainingSeconds(until deadline: Date, at now: Date) -> Int {
        max(0, Int(ceil(deadline.timeIntervalSince(now))))
    }

    static func label(until deadline: Date, at now: Date) -> String {
        let seconds = remainingSeconds(until: deadline, at: now)
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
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
import OSLog

private enum AutoVisitLog {
    static let logger = Logger(subsystem: "GymTracker", category: "AutoVisit")
}

private enum NoteLog {
    static let logger = Logger(subsystem: "GymTracker", category: "Notes")
}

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

enum PositionActivityError: LocalizedError {
    case missingEvent
    case emptyName

    var errorDescription: String? {
        switch self {
        case .missingEvent: return "The active activity could not be found in saved data."
        case .emptyName: return "Enter a name for this position."
        }
    }
}

enum LearnRecordingError: LocalizedError {
    case missingVisit
    case missingPosition
    case unfinishedSession
    case overlappingActivity

    var errorDescription: String? {
        switch self {
        case .missingVisit: return "This visit is no longer available."
        case .missingPosition: return "Choose a saved gym position for this activity."
        case .unfinishedSession: return "Stop Learn Mode before recording its activity."
        case .overlappingActivity: return "An activity is already recorded during this time."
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
    private(set) var positions: [Zone] = []
    private(set) var positionHistory: [PositionActivityLog] = []
    private(set) var selectedPositionID: UUID?
    private(set) var activitySession = ActivitySessionCore()
    var selectedMembershipCardID: UUID?
    private(set) var authState: LocationAuthState = .notDetermined
    private(set) var lastActivityGuess: ActivityGuess?
    var pendingReveal: Reveal?
    var showBarcode = false
    var persistenceError: String?
    private(set) var autoCheckInDeadline: Date?
    private(set) var autoCheckOutDeadline: Date?
    private(set) var gymBoundaryState: GymBoundaryState = .unknown
    private(set) var pinCalibrationMessage: String?
    /// Automatic check-in starts on unless the user explicitly turned it off.
    var autoCheckInEnabled: Bool {
        get {
            access(keyPath: \.autoCheckInEnabled)
            return AutoCheckInPreference.isEnabled(
                storedValue: UserDefaults.standard.object(forKey: Keys.autoCheckIn) as? Bool
            )
        }
        set {
            withMutation(keyPath: \.autoCheckInEnabled) {
                UserDefaults.standard.set(newValue, forKey: Keys.autoCheckIn)
            }
            cancelPendingAutoCheckIn()
            if newValue && appIsActive { location.refreshRegionState() }
        }
    }
    var autoCheckInDelayMinutes: Int {
        get {
            access(keyPath: \.autoCheckInDelayMinutes)
            return Self.savedDelay(for: Keys.autoCheckInDelay)
        }
        set {
            withMutation(keyPath: \.autoCheckInDelayMinutes) {
                UserDefaults.standard.set(Self.clampedDelay(newValue), forKey: Keys.autoCheckInDelay)
            }
            cancelPendingAutoCheckIn()
            if autoCheckInEnabled && appIsActive { location.refreshRegionState() }
        }
    }
    var autoCheckOutDelayMinutes: Int {
        get {
            access(keyPath: \.autoCheckOutDelayMinutes)
            return Self.savedDelay(for: Keys.autoCheckOutDelay)
        }
        set {
            withMutation(keyPath: \.autoCheckOutDelayMinutes) {
                UserDefaults.standard.set(Self.clampedDelay(newValue), forKey: Keys.autoCheckOutDelay)
            }
            cancelPendingAutoCheckOut(reason: "delay_changed")
            if openVisit != nil && appIsActive { location.refreshRegionState() }
        }
    }
    private static func clampedDelay(_ value: Int) -> Int { min(max(value, 1), 30) }
    private static func savedDelay(for key: String) -> Int {
        let value = UserDefaults.standard.integer(forKey: key)
        return value == 0 ? 5 : clampedDelay(value)
    }
    /// User chose to continue without location permission (manual visit actions).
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

    var preferredPositionMethod: PositionSelectionMethod {
        get {
            access(keyPath: \.preferredPositionMethod)
            return PositionSelectionMethod(rawValue: UserDefaults.standard.string(forKey: Keys.positionMethod) ?? "") ?? .manual
        }
        set {
            withMutation(keyPath: \.preferredPositionMethod) {
                UserDefaults.standard.set(newValue.rawValue, forKey: Keys.positionMethod)
            }
        }
    }

    var positionSuggestionDelayMinutes: Int {
        get {
            access(keyPath: \.positionSuggestionDelayMinutes)
            let saved = UserDefaults.standard.integer(forKey: Keys.positionDelay)
            return saved == 0 ? 5 : min(max(saved, 1), 30)
        }
        set {
            withMutation(keyPath: \.positionSuggestionDelayMinutes) {
                UserDefaults.standard.set(min(max(newValue, 1), 30), forKey: Keys.positionDelay)
            }
        }
    }

    var visitState: VisitState { core.state }

    var selectedPosition: Zone? { positions.first { $0.id == selectedPositionID } }

    func recordFTMSCaptureTap(machineID: UUID) {
        FTMSCaptureDiagnostics.recordTap(machineID: machineID, in: analytics)
    }

    func recordFTMSCaptureImmediateResult(machineID: UUID, event: String,
                                          errorDomain: String?, errorCode: Int?) {
        FTMSCaptureDiagnostics.recordImmediateResult(machineID: machineID, event: event,
                                                     errorDomain: errorDomain, errorCode: errorCode,
                                                     in: analytics)
    }

    var displayedMembershipCard: MembershipCard? {
        membershipCards.first { $0.id == selectedMembershipCardID }
            ?? membershipCards.first { $0.isDefault }
            ?? membershipCards.first
    }

    @ObservationIgnored private let context: ModelContext
    @ObservationIgnored private let location: LocationService
    @ObservationIgnored private let inference: ActivityInferenceService
    @ObservationIgnored private let driving: DrivingEvidenceService
    @ObservationIgnored private let analytics: AnalyticsService
    @ObservationIgnored private let sync: SyncProvider
    @ObservationIgnored private let calendar: Calendar
    @ObservationIgnored private let clock: () -> Date
    @ObservationIgnored private var lastHeading: HeadingSample?
    @ObservationIgnored private var appIsActive = false
    @ObservationIgnored private var delayedCheckIn = DelayedCheckIn()
    @ObservationIgnored private var autoCheckInTask: Task<Void, Never>?
    @ObservationIgnored private var delayedCheckOut = DelayedCheckOut()
    @ObservationIgnored private var autoCheckOutTask: Task<Void, Never>?
    @ObservationIgnored private var isOutsideGym = false
    @ObservationIgnored var onVisitClosed: (() -> Void)?

    private enum Keys {
        static let manualMode = "manualModeAccepted"
        static let healthWrite = "healthWriteEnabled"
        static let autoCheckIn = "autoCheckInEnabled"
        static let autoCheckInDelay = "autoCheckInDelayMinutes"
        static let autoCheckOutDelay = "autoCheckOutDelayMinutes"
        static let pendingCheckInDate = "pendingAutoCheckInDate"
        static let pendingCheckOutDate = "pendingAutoCheckOutDate"
        static let pendingCheckOutVisitID = "pendingAutoCheckOutVisitID"
        static let positionMethod = "preferredPositionMethod"
        static let positionDelay = "positionSuggestionDelayMinutes"
        static let staleNudgeId = "stale-session-nudge"
        static let weeklyId = "weekly-summary"
        static let barcodeReminderId = "gym-barcode-reminder"
    }

    init(context: ModelContext,
         location: LocationService,
         inference: ActivityInferenceService,
         driving: DrivingEvidenceService = CoreMotionDrivingEvidence(),
         analytics: AnalyticsService,
         sync: SyncProvider = NoOpSyncProvider(),
         calendar: Calendar = .current,
         clock: @escaping () -> Date = Date.init) {
        self.context = context
        self.location = location
        self.inference = inference
        self.driving = driving
        self.analytics = analytics
        self.sync = sync
        self.calendar = calendar
        self.clock = clock
        self.authState = location.authState

        gym = fetchGym()
        if let gym {
            refreshMembershipCards(for: gym.id)
            refreshPositions(for: gym.id)
            migrateLegacyMembership(for: gym.id)
        }
        restoreOpenVisit()
        restorePendingBoundaries()
        bindLocation()
        if let gym, authState == .authorizedAlways || authState == .whileUsing {
            location.startMonitoring(gym: gym)
        }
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
            if state == .authorizedAlways || state == .whileUsing, let gym = self.gym {
                self.location.startMonitoring(gym: gym)
                AutoVisitLog.logger.info("check_in_location_ready authorization=\(state.rawValue, privacy: .public)")
            } else {
                self.location.stopMonitoring()
                self.gymBoundaryState = .unknown
                self.cancelPendingAutoCheckIn()
                AutoVisitLog.logger.info("check_in_location_unavailable authorization=\(state.rawValue, privacy: .public)")
            }
        }
    }

    // MARK: Transition intents (the only paths that change VisitState)

    func setAppActive(_ active: Bool) {
        appIsActive = active
        AutoVisitLog.logger.info("app_active changed=\(active) visit_open=\(self.openVisit != nil)")
        if active && (openVisit != nil || autoCheckInEnabled) {
            location.refreshRegionState()
        }
    }

    private func handleGymRegionState(inside: Bool) {
        gymBoundaryState = inside ? .inside : .outside
        isOutsideGym = !inside
        let action = AutomaticVisitAction.decide(inside: inside, hasOpenVisit: openVisit != nil,
                                                  autoCheckInEnabled: autoCheckInEnabled,
                                                  authorization: authState, appIsActive: appIsActive)
        AutoVisitLog.logger.info("region_state inside=\(inside) visit_open=\(self.openVisit != nil) action=\(String(describing: action), privacy: .public) authorization=\(self.authState.rawValue, privacy: .public) app_active=\(self.appIsActive) auto_enabled=\(self.autoCheckInEnabled)")
        switch action {
        case .cancelEntry:
            cancelPendingAutoCheckIn()
            return
        case .cancelExit:
            cancelPendingAutoCheckOut(reason: "inside_report")
            return
        case .waitOutside:
            guard let visit = openVisit else { return }
            traceCheckout(.outsideReported, visitID: visit.id)
            let isNewCountdown = delayedCheckOut.visitID != visit.id || delayedCheckOut.startedAt == nil
            delayedCheckOut.start(visitID: visit.id, at: clock(), delayMinutes: autoCheckOutDelayMinutes)
            autoCheckOutDeadline = delayedCheckOut.deadline
            persistPendingBoundaries()
            if isNewCountdown {
                traceCheckout(.countdownStarted, visitID: visit.id, deadline: delayedCheckOut.deadline)
            }
            evaluatePendingAutoCheckOut()
            return
        case .waitInside:
            break
        }
        guard autoCheckInEnabled, openVisit == nil else { return }
        let now = clock()
        delayedCheckIn.start(at: now, delayMinutes: autoCheckInDelayMinutes)
        persistPendingBoundaries()
        autoCheckInDeadline = delayedCheckIn.deadline
        AutoVisitLog.logger.info("check_in_pending deadline_set=\(self.delayedCheckIn.deadline != nil)")
        if let startedAt = delayedCheckIn.eligibleStart(at: now) {
            AutoVisitLog.logger.info("check_in_requested source=auto_delay authorization=\(self.authState.rawValue, privacy: .public)")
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
        persistPendingBoundaries()
    }

    private func evaluatePendingAutoCheckOut() {
        guard let visit = openVisit, isOutsideGym,
              delayedCheckOut.visitID == visit.id else { return }
        let now = clock()
        if let deadline = delayedCheckOut.deadline, now >= deadline {
            traceCheckout(.deadlineChecked, visitID: visit.id, deadline: deadline)
        }
        if autoCheckOutTask == nil, let deadline = delayedCheckOut.deadline {
            AutoVisitLog.logger.info("check_out_pending outside=true driving_required=true deadline_reached=\(now >= deadline)")
            let nextCheck = max(1, deadline > now ? deadline.timeIntervalSince(now) : 60)
            autoCheckOutTask = Task { [weak self] in
                do {
                    try await Task.sleep(nanoseconds: UInt64(nextCheck * 1_000_000_000))
                } catch { return }
                self?.autoCheckOutTask = nil
                self?.location.refreshRegionState()
            }
        }
        let pendingID = visit.id
        // Historical activity may arrive after iOS resumes a suspended app.
        let motionStart = delayedCheckOut.startedAt ?? now
        Task { [weak self, driving] in
            let automotive = await driving.wasDriving(from: motionStart, to: now)
            guard let self, self.isOutsideGym,
                  self.openVisit?.id == pendingID,
                  self.delayedCheckOut.visitID == pendingID else { return }
            AutoVisitLog.logger.info("driving_evidence high_confidence=\(automotive) outside=true deadline_reached=\(self.clock() >= (self.delayedCheckOut.deadline ?? .distantFuture))")
            self.traceCheckout(.drivingChecked, visitID: pendingID, isDriving: automotive,
                               deadline: self.delayedCheckOut.deadline)
            if automotive,
               let end = self.delayedCheckOut.eligibleEnd(for: pendingID,
                                                            at: self.clock(),
                                                            isOutside: true,
                                                            isDriving: true) {
                AutoVisitLog.logger.info("check_out_decision reason=outside_and_driving")
                self.checkOut(at: end, source: "auto_driving")
            }
        }
    }

    private func cancelPendingAutoCheckOut(reason: String = "visit_closed") {
        if let visitID = delayedCheckOut.visitID {
            traceCheckout(.countdownCanceled, visitID: visitID,
                          deadline: delayedCheckOut.deadline, source: reason)
        }
        delayedCheckOut.cancel()
        autoCheckOutDeadline = nil
        autoCheckOutTask?.cancel()
        autoCheckOutTask = nil
        persistPendingBoundaries()
    }

    private func restorePendingBoundaries() {
        let defaults = UserDefaults.standard
        if autoCheckInEnabled, openVisit == nil,
           let started = defaults.object(forKey: Keys.pendingCheckInDate) as? Date {
            delayedCheckIn = DelayedCheckIn(startedAt: started,
                                             interval: TimeInterval(autoCheckInDelayMinutes * 60))
            autoCheckInDeadline = delayedCheckIn.deadline
        }
        if let visit = openVisit,
           let id = defaults.string(forKey: Keys.pendingCheckOutVisitID).flatMap(UUID.init(uuidString:)),
           id == visit.id,
           let started = defaults.object(forKey: Keys.pendingCheckOutDate) as? Date {
            delayedCheckOut = DelayedCheckOut(visitID: id, startedAt: started,
                                               interval: TimeInterval(autoCheckOutDelayMinutes * 60))
            autoCheckOutDeadline = delayedCheckOut.deadline
        }
        persistPendingBoundaries()
        AutoVisitLog.logger.info("pending_boundaries_restored entry=\(self.delayedCheckIn.startedAt != nil) exit=\(self.delayedCheckOut.startedAt != nil)")
    }

    private func persistPendingBoundaries() {
        let defaults = UserDefaults.standard
        defaults.set(delayedCheckIn.startedAt, forKey: Keys.pendingCheckInDate)
        defaults.set(delayedCheckOut.startedAt, forKey: Keys.pendingCheckOutDate)
        defaults.set(delayedCheckOut.visitID?.uuidString, forKey: Keys.pendingCheckOutVisitID)
        AutoVisitLog.logger.info("pending_boundaries_saved entry=\(self.delayedCheckIn.startedAt != nil) exit=\(self.delayedCheckOut.startedAt != nil)")
    }

    func handle(_ event: RegionEvent) {
        guard gym != nil else { return }
        AutoVisitLog.logger.info("region_event type=\(event == .entered ? "entry" : "exit", privacy: .public) visit_open=\(self.openVisit != nil)")
        if event == .entered {
            handleGymRegionState(inside: true)
            return
        }
        if openVisit == nil {
            cancelPendingAutoCheckIn()
            analytics.log("phantom_exit_ignored", headingPayload())
            return
        }
        if let visitID = openVisit?.id {
            traceCheckout(.regionExit, visitID: visitID)
        }
        handleGymRegionState(inside: false)
    }

    func checkIn(source: String = "manual") {
        let shouldCalibratePin = source == "manual" && openVisit == nil && gymBoundaryState != .inside
        checkIn(at: clock(), source: source)
        if shouldCalibratePin, openVisit != nil { calibrateGymPinFromManualCheckIn() }
    }

    private func calibrateGymPinFromManualCheckIn() {
        guard let gym else { return }
        let gymID = gym.id
        let originalLatitude = gym.latitude
        let originalLongitude = gym.longitude
        let spec = GeofenceSpec(identifier: gymID.uuidString, latitude: originalLatitude,
                               longitude: originalLongitude, radiusMeters: gym.radiusMeters)
        pinCalibrationMessage = "Checking your location to improve the gym boundary…"
        analytics.log("gym_pin_calibration", ["stage": "requested"])
        location.requestCurrentLocation { [weak self] fix in
            guard let self, let currentGym = self.gym, currentGym.id == gymID,
                  currentGym.latitude == originalLatitude,
                  currentGym.longitude == originalLongitude else { return }
            guard let fix else {
                self.pinCalibrationMessage = "Gym pin unchanged: a current location was unavailable. You can adjust it in Gym setup."
                self.analytics.log("gym_pin_calibration", ["stage": "skipped", "reason": "location_unavailable"])
                return
            }
            if let reason = GymPinCalibration.rejection(for: fix, gym: spec, now: self.clock()) {
                self.pinCalibrationMessage = "Gym pin unchanged: location was \(reason == .tooFar ? "too far from the saved gym" : "not accurate enough"). Check it in Gym setup."
                self.analytics.log("gym_pin_calibration", ["stage": "skipped", "reason": reason.rawValue])
                return
            }
            currentGym.latitude = fix.latitude
            currentGym.longitude = fix.longitude
            do {
                try self.context.save()
                self.gymBoundaryState = .unknown
                self.cancelPendingAutoCheckOut(reason: "gym_pin_updated")
                self.location.startMonitoring(gym: currentGym)
                self.scheduleBarcodeReminder(for: currentGym)
                self.pinCalibrationMessage = "Gym center updated from this check-in. Waiting for the new boundary report."
                self.analytics.log("gym_pin_calibration", ["stage": "saved",
                                                            "accuracy_m": "\(Int(fix.horizontalAccuracy.rounded()))"])
            } catch {
                self.context.rollback()
                self.gym = self.fetchGym()
                self.pinCalibrationMessage = "Could not save the gym center. Check the pin in Gym setup."
                self.persistenceError = "Could not save the gym center: \(error.localizedDescription)"
                self.analytics.log("gym_pin_calibration", ["stage": "save_failed"])
            }
        }
    }

    private func checkIn(at date: Date, source: String) {
        if source == "shake" {
            ShakeCheckInLog.logger.info("check_in_action_started")
        }
        guard let gym else {
            if source == "shake" {
                ShakeCheckInLog.logger.info("check_in_rejected reason=no_gym")
            }
            return
        }
        guard let opened = core.manualCheckIn(gymId: gym.id, now: date,
                                              streakDay: streakDayForNewVisit(now: date)) else {
            if source == "shake" {
                ShakeCheckInLog.logger.info("check_in_rejected reason=visit_already_open")
            }
            return
        }
        cancelPendingAutoCheckIn()
        persistOpened(opened, source: source)
        // A manual check-in establishes a new visit; wait for fresh boundary evidence.
        cancelPendingAutoCheckOut(reason: "new_check_in")
        isOutsideGym = false
        location.refreshRegionState()
    }

    func checkOut(source: String = "manual") {
        checkOut(at: clock(), source: source)
    }

    private func checkOut(at date: Date, source: String) {
        guard let visitID = openVisit?.id else {
            analytics.log("checkout_trace", ["stage": "checkout_ignored", "source": source,
                                             "reason": "no_open_visit"])
            AutoVisitLog.logger.info("checkout_trace stage=checkout_ignored reason=no_open_visit")
            return
        }
        traceCheckout(.checkoutRequested, visitID: visitID,
                      deadline: delayedCheckOut.deadline, source: source)
        guard let closed = core.manualCheckOut(now: date) else { return }
        persistClosed(closed, source: source)
    }

    private func traceCheckout(_ stage: CheckoutTrace.Stage, visitID: UUID,
                               isDriving: Bool? = nil, deadline: Date? = nil,
                               source: String? = nil) {
        CheckoutTrace(visitID: visitID, stage: stage, isOutside: isOutsideGym,
                      isDriving: isDriving, deadline: deadline, source: source)
            .record(in: analytics)
        AutoVisitLog.logger.info("checkout_trace stage=\(stage.rawValue, privacy: .public) visit_id=\(visitID.uuidString, privacy: .private)")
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
            restoreActiveActivity()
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
            if source == "auto_delay" {
                AutoVisitLog.logger.error("check_in_save_failed source=auto_delay")
            }
            if source == "shake" {
                ShakeCheckInLog.logger.error("check_in_save_failed")
            }
            return
        }
        openVisit = visit
        if source == "auto_delay" {
            AutoVisitLog.logger.info("check_in_saved source=auto_delay state=checked_in")
        }
        if source == "shake" {
            ShakeCheckInLog.logger.info("check_in_saved state=checked_in")
        }
        lastActivityGuess = nil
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
            if let active = activitySession.active {
                let eventID = active.id
                let descriptor = FetchDescriptor<ZoneEvent>(predicate: #Predicate { $0.id == eventID })
                guard let event = try context.fetch(descriptor).first else {
                    throw PositionActivityError.missingEvent
                }
                event.endTime = snap.checkOutTime
            }
            try context.save()
        } catch {
            context.rollback()
            core.restore(openVisit: previous)
            persistenceError = "Check-out was not saved: \(error.localizedDescription)"
            AutoVisitLog.logger.error("check_out_save_failed")
            traceCheckout(.checkoutSaveFailed, visitID: visit.id, source: source)
            return
        }
        traceCheckout(.checkoutSaved, visitID: visit.id, source: source)
        cancelPendingAutoCheckOut()
        openVisit = nil
        onVisitClosed?()
        _ = activitySession.finish()
        selectedPositionID = nil
        lastActivityGuess = nil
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

    func saveVisitNote(id: UUID, text: String) throws {
        let descriptor = FetchDescriptor<Visit>(predicate: #Predicate { $0.id == id })
        guard let visit = try context.fetch(descriptor).first else {
            NoteLog.logger.error("visit_note_missing")
            throw VisitCorrectionError.visitNotFound
        }
        visit.note = text.isEmpty ? nil : text
        do {
            try context.save()
            NoteLog.logger.info("visit_note_saved empty=\(text.isEmpty)")
        } catch {
            context.rollback()
            NoteLog.logger.error("visit_note_save_failed")
            throw error
        }
    }

    func activityNote(id: UUID) throws -> String? {
        let descriptor = FetchDescriptor<ZoneEvent>(predicate: #Predicate { $0.id == id })
        guard let event = try context.fetch(descriptor).first else {
            NoteLog.logger.error("activity_note_missing")
            throw PositionActivityError.missingEvent
        }
        return event.note
    }

    func saveActivityNote(id: UUID, text: String) throws {
        let descriptor = FetchDescriptor<ZoneEvent>(predicate: #Predicate { $0.id == id })
        guard let event = try context.fetch(descriptor).first else {
            NoteLog.logger.error("activity_note_missing")
            throw PositionActivityError.missingEvent
        }
        event.note = text.isEmpty ? nil : text
        do {
            try context.save()
            NoteLog.logger.info("activity_note_saved empty=\(text.isEmpty)")
        } catch {
            context.rollback()
            NoteLog.logger.error("activity_note_save_failed")
            throw error
        }
    }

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
        do { try refreshPositionHistory() }
        catch { persistenceError = "Could not refresh activity history: \(error.localizedDescription)" }
        scheduleWeeklySummary()
        analytics.log("visit_deleted", ["id": id.uuidString,
                                        "zone_events": "\(relatedEvents.count)"])
    }

    func mergeVisits(ids: Set<UUID>, learnMode: LearnModeRecorder) throws {
        let selected = try context.fetch(FetchDescriptor<Visit>())
            .filter { ids.contains($0.id) }
        guard selected.count == ids.count else { throw VisitMergeError.visitNotFound }
        let plan = try VisitMergePlan(selected.map(\.snapshot), calendar: calendar)
        guard let primary = selected.first(where: { $0.id == plan.primaryID }) else {
            throw VisitMergeError.visitNotFound
        }
        let sources = Set(plan.sourceIDs)
        let relatedEvents = try context.fetch(FetchDescriptor<ZoneEvent>())
            .filter { sources.contains($0.visitId) }
        let ordered = selected.sorted { $0.checkInTime < $1.checkInTime }
        let notes = ordered.compactMap { visit -> (Date, String)? in
            guard let note = visit.note, !note.isEmpty else { return nil }
            return (visit.checkInTime, note)
        }
        let combinedNote = notes.count <= 1 ? notes.first?.1 : notes.map {
            "\($0.0.formatted(date: .abbreviated, time: .shortened))\n\($0.1)"
        }.joined(separator: "\n\n")
        let lastCheckoutSource = selected.max {
            ($0.checkOutTime ?? .distantPast) < ($1.checkOutTime ?? .distantPast)
        }?.checkOutSource

        let previousSessions = try learnMode.reassignSessions(from: sources, to: primary.id)
        do {
            primary.checkOutTime = plan.checkOut
            primary.checkOutSource = lastCheckoutSource
            primary.note = combinedNote
            for event in relatedEvents { event.visitId = primary.id }
            for visit in selected where sources.contains(visit.id) { context.delete(visit) }
            try recalculateStreakDays()
            try context.save()
        } catch {
            context.rollback()
            do { try learnMode.restoreSessions(previousSessions) }
            catch { persistenceError = "Visit merge failed and Learn Mode links could not be restored: \(error.localizedDescription)" }
            throw error
        }

        if let reveal = pendingReveal, sources.contains(reveal.visitId) { pendingReveal = nil }
        refreshOpenSessionAfterCorrection()
        do { try refreshPositionHistory() }
        catch { persistenceError = "Could not refresh activity history: \(error.localizedDescription)" }
        scheduleWeeklySummary()
        analytics.log("visits_merged", ["retained_id": primary.id.uuidString,
                                        "source_count": "\(sources.count)",
                                        "activity_count": "\(relatedEvents.count)",
                                        "learn_report_count": "\(previousSessions.filter { sources.contains($0.visitID) }.count)"])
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
        restoreActiveActivity()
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
            refreshPositions(for: gym.id)
            migrateLegacyMembership(for: gym.id)
            gymBoundaryState = .unknown
            pinCalibrationMessage = nil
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

    // MARK: Positions and activity sessions

    func refreshPositions(for gymID: UUID) {
        do {
            let descriptor = FetchDescriptor<Zone>(predicate: #Predicate { $0.gymId == gymID })
            positions = try context.fetch(descriptor).sorted {
                $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
            try refreshPositionHistory()
        } catch {
            persistenceError = "Could not read saved positions: \(error.localizedDescription)"
        }
    }

    private func refreshPositionHistory() throws {
        let knownIDs = Set(positions.map(\.id))
        let events = try context.fetch(FetchDescriptor<ZoneEvent>())
        positionHistory = events.compactMap { event in
            guard knownIDs.contains(event.zoneId), event.source == .confirmed else { return nil }
            return PositionActivityLog(visitID: event.visitId, positionID: event.zoneId,
                                       activity: event.activityType,
                                       weekday: calendar.component(.weekday, from: event.startTime),
                                       date: event.startTime)
        }
    }

    func confirmLearnedSession(_ session: LearnSession, positionID: UUID,
                               activity: ActivityType) throws {
        LearnModeLog.logger.info("confirmation_requested")
        guard let end = session.endedAt, end > session.startedAt else {
            LearnModeLog.logger.info("confirmation_rejected reason=unfinished")
            throw LearnRecordingError.unfinishedSession
        }
        let visitID = session.visitID
        let visitDescriptor = FetchDescriptor<Visit>(predicate: #Predicate { $0.id == visitID })
        guard let visit = try context.fetch(visitDescriptor).first else {
            LearnModeLog.logger.info("confirmation_rejected reason=missing_visit")
            throw LearnRecordingError.missingVisit
        }
        let zoneDescriptor = FetchDescriptor<Zone>(predicate: #Predicate { $0.id == positionID })
        guard let zone = try context.fetch(zoneDescriptor).first, zone.gymId == visit.gymId else {
            LearnModeLog.logger.info("confirmation_rejected reason=missing_position")
            throw LearnRecordingError.missingPosition
        }
        let start = max(session.startedAt, visit.checkInTime)
        let clippedEnd = min(end, visit.checkOutTime ?? end)
        guard clippedEnd > start else {
            LearnModeLog.logger.info("confirmation_rejected reason=outside_visit")
            throw LearnRecordingError.unfinishedSession
        }
        let events = try context.fetch(FetchDescriptor<ZoneEvent>(
            predicate: #Predicate { $0.visitId == visitID }))
        guard !LearningAnalyzer.overlapsExistingActivity(events.map(\.snapshot),
                                                         from: start, to: clippedEnd) else {
            LearnModeLog.logger.info("confirmation_rejected reason=overlap")
            throw LearnRecordingError.overlappingActivity
        }
        context.insert(ZoneEvent(id: session.id, visitId: visitID, zoneId: positionID,
                                 activity: activity, start: start, end: clippedEnd,
                                 confidence: 1, source: .confirmed))
        do {
            try context.save()
            LearnModeLog.logger.info("confirmation_saved")
            do { try refreshPositionHistory() }
            catch { persistenceError = "Could not refresh activity suggestions: \(error.localizedDescription)" }
        } catch {
            context.rollback()
            LearnModeLog.logger.error("confirmation_save_failed")
            throw error
        }
    }

    @discardableResult
    func savePosition(id: UUID? = nil, name: String, usualActivity: ActivityType?,
                      machineCode: String?) -> Bool {
        guard let gym else { return false }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            persistenceError = PositionActivityError.emptyName.localizedDescription
            return false
        }
        let normalized = machineCode.map(PositionMatcher.normalizedCode)
        let savedCode = normalized?.isEmpty == true ? nil : normalized
        var savedID = id
        if let id, let position = positions.first(where: { $0.id == id && $0.gymId == gym.id }) {
            position.name = trimmedName
            position.usualActivity = usualActivity
            position.machineCode = savedCode
        } else {
            let newPosition = Zone(gymId: gym.id, name: trimmedName,
                                   machineCode: savedCode, usualActivity: usualActivity)
            savedID = newPosition.id
            context.insert(newPosition)
        }
        do {
            try context.save()
            refreshPositions(for: gym.id)
            if openVisit != nil { selectedPositionID = savedID }
            return true
        } catch {
            context.rollback()
            refreshPositions(for: gym.id)
            persistenceError = "Position was not saved: \(error.localizedDescription)"
            return false
        }
    }

    func retirePosition(_ id: UUID) {
        guard let position = positions.first(where: { $0.id == id }) else { return }
        if activitySession.active?.positionID == id || activitySession.paused?.positionID == id {
            guard finishActivity() else { return }
        }
        position.retiredAt = clock()
        do {
            try context.save()
            if selectedPositionID == id { selectedPositionID = nil }
            if let gym { refreshPositions(for: gym.id) }
        } catch {
            context.rollback()
            persistenceError = "Position was not retired: \(error.localizedDescription)"
        }
    }

    func matchingPositions(for code: String) -> [Zone] {
        let ids = Set(PositionMatcher.matches(code: code, positions: positions.map(\.record)).map(\.id))
        return positions.filter { ids.contains($0.id) }
    }

    func selectPosition(_ id: UUID) {
        guard positions.contains(where: { $0.id == id && !$0.isRetired }) else { return }
        selectedPositionID = id
    }

    func activitySuggestion(for position: Zone) -> ActivitySuggestion? {
        PositionSuggester.activity(for: position.id, history: positionHistory,
                                   weekday: calendar.component(.weekday, from: clock()),
                                   usualActivity: position.usualActivity,
                                   excludingVisitID: openVisit?.id)
    }

    func suggestedPosition(at date: Date, obeyDelay: Bool = true) -> PositionSuggestion? {
        guard let visit = openVisit, selectedPositionID == nil else { return nil }
        if obeyDelay {
            guard preferredPositionMethod == .suggest,
                  date.timeIntervalSince(visit.checkInTime) >= Double(positionSuggestionDelayMinutes * 60) else {
                return nil
            }
        }
        return PositionSuggester.position(from: positions.map(\.record), history: positionHistory,
                                          weekday: calendar.component(.weekday, from: date),
                                          excludingVisitID: visit.id)
    }

    @discardableResult
    func startActivity(_ activity: ActivityType) -> Bool {
        guard let visit = openVisit, let position = selectedPosition, !position.isRetired else { return false }
        let time = clock()
        var next = activitySession
        let change = next.start(positionID: position.id, activity: activity, at: time)
        do {
            if let closed = change.closed {
                let eventID = closed.id
                let descriptor = FetchDescriptor<ZoneEvent>(predicate: #Predicate { $0.id == eventID })
                guard let oldEvent = try context.fetch(descriptor).first else {
                    throw PositionActivityError.missingEvent
                }
                oldEvent.endTime = time
            }
            context.insert(ZoneEvent(id: change.started.id, visitId: visit.id,
                                     zoneId: position.id, activity: activity,
                                     start: time, confidence: 1, source: .confirmed))
            try context.save()
            activitySession = next
            do { try refreshPositionHistory() }
            catch { persistenceError = "Could not refresh activity history: \(error.localizedDescription)" }
            return true
        } catch {
            context.rollback()
            persistenceError = "Activity was not started: \(error.localizedDescription)"
            return false
        }
    }

    @discardableResult
    func pauseActivity() -> Bool {
        closeActivity(pausing: true)
    }

    @discardableResult
    func finishActivity() -> Bool {
        closeActivity(pausing: false)
    }

    @discardableResult
    func resumeActivity() -> Bool {
        guard let visit = openVisit,
              let pausedPositionID = activitySession.paused?.positionID,
              positions.contains(where: { $0.id == pausedPositionID && !$0.isRetired }) else {
            return false
        }
        var next = activitySession
        guard let started = next.resume(at: clock()) else { return false }
        context.insert(ZoneEvent(id: started.id, visitId: visit.id, zoneId: started.positionID,
                                 activity: started.activity, start: started.startTime,
                                 confidence: 1, source: .confirmed))
        do {
            try context.save()
            activitySession = next
            do { try refreshPositionHistory() }
            catch { persistenceError = "Could not refresh activity history: \(error.localizedDescription)" }
            return true
        } catch {
            context.rollback()
            persistenceError = "Activity was not resumed: \(error.localizedDescription)"
            return false
        }
    }

    private func closeActivity(pausing: Bool) -> Bool {
        var next = activitySession
        let closed = pausing ? next.pause() : next.finish()
        guard let closed else {
            activitySession = next
            return true
        }
        do {
            let eventID = closed.id
            let descriptor = FetchDescriptor<ZoneEvent>(predicate: #Predicate { $0.id == eventID })
            guard let event = try context.fetch(descriptor).first else {
                throw PositionActivityError.missingEvent
            }
            event.endTime = clock()
            try context.save()
            activitySession = next
            do { try refreshPositionHistory() }
            catch { persistenceError = "Could not refresh activity history: \(error.localizedDescription)" }
            return true
        } catch {
            context.rollback()
            persistenceError = "Activity was not saved: \(error.localizedDescription)"
            return false
        }
    }

    private func restoreActiveActivity() {
        guard let visit = openVisit else {
            activitySession.restore(nil)
            selectedPositionID = nil
            return
        }
        let id = visit.id
        do {
            var descriptor = FetchDescriptor<ZoneEvent>(
                predicate: #Predicate { $0.visitId == id && $0.endTime == nil },
                sortBy: [SortDescriptor(\.startTime, order: .reverse)])
            descriptor.fetchLimit = 1
            if let event = try context.fetch(descriptor).first {
                activitySession.restore(ActivitySegmentSnapshot(id: event.id,
                                                                positionID: event.zoneId,
                                                                activity: event.activityType,
                                                                startTime: event.startTime))
                selectedPositionID = positions.first(where: { $0.id == event.zoneId })?.id
            } else {
                activitySession.restore(nil)
            }
        } catch {
            persistenceError = "Could not restore the active activity: \(error.localizedDescription)"
        }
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
