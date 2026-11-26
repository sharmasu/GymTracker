# GYM_TRACKER_MASTER.md

**Personal Gym Attendance Tracker (iOS): Master Rebuild Document**

This is the single source of truth for rebuilding the project from scratch. It consolidates the product vision, features, behavioral design, data model, architecture, security, legal, distribution, and build order from the design session.

> **Note on code:** The original Swift files from the design session (Section 11) were not available when this document was written. The code blocks in Section 14 are *reference skeletons reconstructed from the spec*. They are not the original files. Treat them as a starting point and the spec text as authoritative.

---

## Table of Contents
1. Product Vision
2. Core Features (MVP)
   - Implementation Status
3. Behavioral Design (Stickiness FRs)
4. Data Model (SwiftData)
5. Security
6. Scalability Seams
7. Legal
8. Distribution
9. Build Order
10. Open Questions
11. Files Created This Session
12. Known Issue & Mitigation
13. Tech Stack
14. Reference Skeletons (reconstructed)
15. Rebuild Checklist for a New Grok Instance

---

## 1. Product Vision

- **Solo-first, local-only** iOS gym attendance tracker.
- **Creator = sole consumer** initially.
- **Later:** shareable via a **TestFlight external link** sent to friends over WhatsApp, LinkedIn, or Facebook.
  - TestFlight external links need no full App Store review, only a lighter beta review (about 1 day).
  - The **Apple Developer Program ($99/year)** is required.
- **Future:** optional cloud sync, community aggregates, commercialization.

---

## 2. Core Features (MVP)

### 2.1 Check-in
- Shows the gym membership **barcode screen**.
- Pinch-to-zoom, rotate, and a **brightness boost toggle** for scanners.

### 2.2 Check-out (hybrid: geofence exit + manual button)
- **Geofence:** circular, **50–80 m radius**, center lat/long taken from Maps.
- iOS throttles background location, so expect a **5–10 minute lag**. That's acceptable for analytics.
- A **manual check-out button** is always available.

### 2.3 In/out state machine
`VisitState` tracks whether a session is open.

| Event | Open visit? | Action |
|---|---|---|
| Region entry | No | If delayed auto check-in is enabled and the app is active, begin a pending 10-minute check-in after confirming the phone is inside the gym region. Otherwise, keep manual check-in available. |
| Region exit | Yes | **Check-out** (close Visit, show reveal) |
| Region exit | No | **Silently ignore** (phantom guard) |
| Region entry | Yes | No-op (already in) |

- The **compass heading** is logged as a *debug confidence signal only* and is **never the decision driver**. Indoor metal and concrete ruin compass accuracy.
- `AppState` is the **single mutator** of `VisitState`.
- An open visit takes precedence over a pending automatic check-in. Manual check-in or leaving the gym cancels the pending timer.

### 2.4 Config screen
- **Long-press to drop a pin** on the map.
- **Radius slider** (50–80 m recommended).
- No direction or heading setup needed.

### 2.5 Semi-automatic zone/activity logging
- **Zone level (3–5 m):** Bluetooth beacons or Wi-Fi positioning.
- **Broad category:** CoreMotion (cardio vs lifting vs walking).
- **Unsolved:** farmer walk vs suitcase carry. **Don't attempt** to tell them apart.
- **Low confidence:** one-tap confirm or correct prompt.
- **Voice input** is the lowest-friction option ("started farmer walks").

### 2.6 Personal analytics
- Monthly visits, total hours, average duration, current streak.
- **Day-of-week heatmap.**
- **Personal bests:** longest session, earliest check-in.
- **Check-out reveal with variable reward:**
  - a personal best trophy,
  - the streak count,
  - an insight line (for example, "your longest Tuesday ever").

### 2.7 Other MVP items
- **Stale-session nudge:** a "Still inside after 3 hours?" notification.
- **Weekly local notification** summarizing visits.
- **Siri shortcut:** "check in" (App Intents).
- **Opt-in Apple Health write** of workout duration (HKWorkout).
- **Empty-state projection** from the first check-in, for example "If you keep this pace, you'll hit 12 visits this month."
- **CSV export** of visits and zone events.
- **Dark mode audit.**

### 2.8 Visit corrections (requested; not yet implemented)
- Show visit history with a way to edit a visit's check-in and check-out times and delete an accidental visit (including duplicate check-ins).
- Before saving changed times, warn that the edit will change duration, streaks, personal bests, and summaries; show the old and new times and require explicit confirmation. Before deletion, warn that the visit and its related zone events will be removed, show the visit date, and require explicit confirmation. These actions must not occur from a swipe alone.
- Require check-out to be after check-in, permit an open visit to have no check-out time, and show a clear validation error for invalid times. Recompute derived statistics and streaks after edits or deletion; reschedule or cancel the stale-session reminder when an open visit changes.
- Keep corrections local to the device and make the updated history immediately visible.

### 2.9 Nearby-gym barcode reminder (implemented in the app; device verification pending)
- Monitor a separate arrival area around the saved gym (250 m) and offer a local notification: **"Near your gym — tap to show your membership barcode."** Tapping it opens the app directly to the barcode, even if a geofence check-in already happened. Keep the barcode available while checked in.
- Request notification permission and respect a denial. Update the reminder when the gym pin changes. Show the barcode without requiring a check-in action, but offer an optional **Check in** button if no visit is open.
- iOS may wake the app in the background for a geofence, but it cannot bring the app to the foreground without a user tap. Arrival timing is approximate and may be delayed; the barcode remains available by opening the app manually.
- A normal front-desk scanner sends its result to the gym's system, not this app. Do not claim that a scan automatically checks the user in. Delayed automatic check-in and the manual **Check in** button remain the ways to log attendance. Scanner-confirmed check-in would require an integration with the gym's access system.

### 2.10 Membership card capture (requested; not yet implemented)
- Let the user scan a physical membership card with the camera or choose a card image from Photos or Files. Detect supported barcodes or QR codes and, when possible, read a printed membership number; let the user review and correct the extracted value before saving it. Preserve the code's symbology when rendering a replacement barcode; a Code 128 image cannot stand in for every QR or other barcode.
- If a card cannot be decoded, let the user keep and display its image as a local fallback. Explain that a photo may not work with every front-desk scanner. Keep manual number entry available.
- Store the captured value or image only on device with appropriate file protection; allow replacing or deleting it. Camera and photo access are requested only when used.

### 2.11 Delayed automatic check-in (implemented in code; device verification pending)
- Add an opt-in **Auto check in after 10 minutes** setting in Gym setup; default it off for existing and new users. With the setting off, check-in is manual. Automatic geofence exit check-out remains available for an open visit.
- When the app is opened or foregrounded at the saved gym, confirm that the phone is inside its geofence and begin one 10-minute countdown. Repeated inside reports must not restart it. Show the expected check-in time on the check-in screen.
- If the phone is still inside at or after the deadline and no visit has opened, create one visit with its check-in time set to the countdown start. A manual check-in, geofence exit, disabling the setting, or an open visit cancels the pending check-in. Never create a duplicate visit.
- The countdown is held in app memory. If iOS terminates the app, opening it again starts a new countdown. Background location callbacks and execution can be delayed, so the check-in may be saved after the 10-minute mark. Confirm on a physical iPhone before calling the feature complete.

### 2.12 Custom exercise catalog and routines (requested; design pending)
- Seed a customizable list of common activities, including treadmill walking or running, cycling, rowing, weight lifting, farmer walks, stretching, and other user-defined activities. Let people add, rename, and retire activities without losing past logs.
- Let a person save reusable routines and quickly record what they actually completed during a visit. Support simple duration entries; timed stages with speed and incline for treadmill routines; and sets with weight, reps, and optional rest for lifting. Users may change individual stages or sets when logging a visit.
- Keep routine entry fast: start from a template, duplicate a stage or set, and provide sensible previous values. Detailed interaction design remains to be agreed with the user.

### 2.13 Gym positions and activity suggestions (requested; design pending)
- Let users create an unlimited list of named gym areas or machine positions and associate activities or routines with each one. Support quick logging of an area and activity during a visit.
- Suggest an activity using the selected area, day of week, and the user's prior logs. Suggestions require confirmation or correction and must not silently record an exercise.
- GPS geofencing identifies arrival at the gym, not a specific indoor machine. Manual area selection, QR labels, and installed Bluetooth beacons are candidate designs; choose the first implementation after the user finishes the position-detection requirement.

### 2.14 Private workout insights (requested; design pending)
- Explore on-device suggestions such as likely routine for today, expected session length, recently used weights or treadmill stages, and unusual gaps in a routine. Show why each suggestion was made and let the user correct it.
- Begin with rules based on saved data; assess Core ML only if a measurable benefit appears. Apple Foundation Models require newer supported systems and devices, so any later model-based feature needs an iOS 17-compatible fallback. Keep workout data local unless the user explicitly chooses a different privacy design.

### Implementation Status (2026-11-26)

This snapshot is based on source review and a successful Xcode build. **Implemented in code** does not mean a geofence, notification, Siri action, or scanner has been verified on a physical device. Keep this table updated as work is completed.

| Feature | Status | Remaining work or verification |
|---|---|---|
| Membership barcode from a typed number; zoom, rotate, brightness | Implemented in code | Verify scanning at the actual front desk. |
| Scan a physical card or import its image | **Not implemented** | Add camera/Photos/Files flows, code detection, review, local image fallback, and correct symbology rendering. |
| Nearby-gym notification that opens the barcode when tapped | Implemented in code; device test pending | Verify notification permission, arrival timing, and tap-through on a real iPhone. iOS cannot open the app in the foreground by itself. |
| Detect that the front-desk scanner accepted a barcode | **Not implemented; gym integration required** | The scanner sends its result to the gym system. Continue to use geofence or manual check-in unless that system offers an integration. |
| Gym map pin and 50–80 m radius | Implemented in code | Verify map interaction and saved coordinates on device. |
| Gym geofence state, automatic exit check-out, manual controls, and phantom-exit guard | Implemented in code; device test pending | Verify background exit and inside/outside state on a physical iPhone. Geofence entry alone no longer creates a visit. |
| Opt-in 10-minute automatic check-in after opening at the gym | Implemented in code; device test pending | Xcode build passed; standalone core suite 66/66 passed; Xcode test plan has 0 tests. Simulator showed the setting and toggle response. Verify inside/outside confirmation, countdown, manual override, and saved start time on a physical iPhone. |
| Custom activities and reusable routines | **Not implemented; design pending** | Agree on the routine and logging interface. |
| Named gym positions and day-of-week activity suggestions | **Not implemented; design pending** | Agree on manual selection or hardware-assisted detection. |
| On-device workout intelligence | **Not implemented; design pending** | Agree on privacy and which insights are useful. |
| Edit check-in/check-out times and delete accidental visits | **Not implemented** | Add history editing, explicit warnings, validation, deletion of related zone events, and recalculation of derived data. |
| Core Motion activity guess and one-tap correction | **Partial** | A single broad guess occurs at check-in; ongoing activity segments are not detected or closed. |
| Bluetooth/Wi-Fi zone positioning and automatic zone events | **Not implemented** | Add zone setup, proximity detection, and real zone IDs. |
| Voice activity input | **Not implemented** | Add the voice capture flow; the `voice` source enum alone is insufficient. |
| Monthly analytics, weekday heatmap, personal bests, streak with monthly freeze, checkout reveal, projection | Implemented in code | Verify presentation on device with realistic history. |
| Three-hour nudge and weekly local summary | Implemented in code; device test pending | Verify authorization and delivery timing on device. |
| Siri check-in shortcut | Implemented in code; device test pending | Test invocation and setup flow with Siri. |
| Opt-in Apple Health workout write | **Partial** | The write code exists, but the app target has no HealthKit entitlement/capability configured; verify authorization and a saved workout. |
| CSV export of visits and zone events | **Partial** | Visits export; zone events do not. |
| Data Protection for the SwiftData store | **Partial** | Store and sidecar files use protection until first unlock so background location events can save visits; target capability setup remains for the next iteration. |
| Dark mode audit and under-10-second core-loop goal | **Not verified** | Run a visual audit and measure the end-to-end flow. |
| App icon, privacy label, and TestFlight distribution | **Not completed** | Finish release assets and distribution setup when preparing to share the app. |

---

## 3. Behavioral Design (Stickiness Functional Requirements)

| ID | Requirement | Rationale / Evidence |
|---|---|---|
| **FR-S1** | Streak with **ONE monthly freeze** | Trophy data: 17-day average streak with a freeze vs 11 without. **Anti-guilt:** 43% of daily users report streak anxiety, and streak-driven apps show strong 30-day but weaker 1-year retention than process-based apps. Design the streak as a **mirror, not a guilt engine**. |
| **FR-S2** | Variable-reward check-out reveal | "Rewards of the hunt," like checking a portfolio in thinkorswim. |
| **FR-S3** | Smart notification timing matched to the user's historical gym window | Can lift open rates 800%+. |
| **FR-S4** | Progressive disclosure | The home screen shows **one action**, and everything else is 2 taps deep. |
| **FR-S5** | IKEA effect | Config investment (gym pin, zones) makes leaving harder. |
| **FR-S6** | Personal bests as one-line callouts | Short, glanceable wins. |
| **FR-S7** | Zero-friction core loop: **under 10 seconds on a bad day** | 44% of health app abandoners cited logging friction. |
| **FR-S8** | First-check-in projection | Instant gratification from zero data. |
| **FR-S9** | **Anti-patterns:** NO leaderboards, NO onboarding badges, NO guilt notifications, NO extrinsic prizes | Protects intrinsic motivation. |

**Inspirations**
- **thinkorswim:** depth without overwhelm (400 indicators, but you see only what you configure), seamless sync, community chat.
- **Duolingo:** users with a 7-day streak are 3.6x more likely to finish the course.

**Shipping priority:** the check-out reveal (FR-S2), the streak freeze (FR-S1), and the empty-state projection (FR-S8) ship first.

---

## 4. Data Model (SwiftData)

### Enums
- **`ActivityType`**: an extensible **raw-string** enum: `incline_walk`, `farmer_walk`, `cycling`, `weights`, `other`. It's stored as a `String` raw value, so new values **never need a migration**. Unknown strings decode to `.other`.
- **`VisitState`**: `checkedOut`, `checkedIn`.

### Models

| Model | Fields |
|---|---|
| **Gym** | `id: UUID`, `name: String`, `latitude: Double`, `longitude: Double`, `radiusMeters: Double` |
| **Zone** | `id: UUID`, `gymId: UUID`, `name: String`, *(future: `beaconUUID: UUID?`)* |
| **Visit** | `id: UUID`, `gymId: UUID`, `checkInTime: Date`, `checkOutTime: Date?`, `duration` (**computed**), `streakDay: Int` |
| **ZoneEvent** | `id: UUID`, `visitId: UUID`, `zoneId: UUID`, `activityType` (raw String), `startTime: Date`, `endTime: Date?`, `confidence: Double`, `source` (`inferred` / `confirmed` / `voice`) |

### AnalyticsService storage
- An **append-only log table** with `timestamp`, `eventName`, and a `payload` dictionary (stored as JSON Data).
- **Retention policy is a FUTURE extension:** one function plus a where-clause (delete rows older than N days), with **no schema migration**.
- Decide later whether the buffer rolls off at 30 days or grows forever. A year of zone events on-device is trivial, and a decade isn't.
- **MVP: let it grow.**

---

## 5. Security

- **iOS Data Protection:** protect the SwiftData store until first unlock, then keep it accessible for background location writes.
- **No Keychain:** there's no backend, no tokens, and no API keys.
- **Zero network calls in MVP.** The app literally cannot phone home.
- **Attack surface** = one local encrypted file.

---

## 6. Scalability Seams

All of these are protocols, with **no-op or local stubs in the MVP**.

| Protocol | MVP implementation | Future |
|---|---|---|
| `SyncProvider` | No-op | Real backend |
| `AnalyticsService` | Local append-only buffer | Remote sink / aggregates |
| `LocationService` | `CLLocationManager` wrapper (region monitoring + heading) | — |
| `ActivityInferenceService` | CoreMotion | Beacons / Wi-Fi / ML |

Every protocol has a **test double**.

**Dependency rule:** everything points **down**, nothing points up. Views depend on AppState, AppState depends on the protocols, and the concrete services implement the protocols. Swapping the `SyncProvider` stub for a real backend means **one new conforming type**, and AppState and the views don't recompile.

```mermaid
flowchart TD
  Views[SwiftUI Views] --> AppState
  AppState --> SyncProvider
  AppState --> AnalyticsService
  AppState --> LocationService
  AppState --> ActivityInferenceService
  AppState --> SwiftData[(SwiftData store, complete protection)]
```

---

## 7. Legal

**The solo, local-only phase carries near-zero risk.** These items matter at scale.

- **VCDPA (Virginia) and CCPA** apply to *businesses*, not solo personal apps, so the solo phase is essentially risk-free.
- **When the app goes multi-user:**
  - A privacy policy (Termly or Iubenda boilerplate, $20–50/yr).
  - In-app consent before location access.
  - Data deletion on request.
  - The App Store **privacy nutrition label**, declaring location as collected even though it stays on-device.
  - FTC: **don't market the app as medical or diagnostic.** The framing is behavioral, not clinical.
  - HIPAA doesn't cover consumer fitness apps.
- **Liability:** a ToS with a limitation-of-liability clause and a data-ownership clause (users own their data, with a license for aggregation only).
- **LLC in Virginia:** about $100 online, and it separates personal assets. Most indies skip it until there's revenue.
- **Indie playbook:** use templates, sequence risky features one at a time, and form a cheap LLC. No lawyer before launch.
- **App Store guideline 4.3 / 1.4.1 risk:** apps that are just personal trackers can be rejected as spam, so frame this as a **general-purpose gym attendance tool**.
- **Info.plist:** `NSLocationAlwaysAndWhenInUseUsageDescription` (and `NSLocationWhenInUseUsageDescription`) must be **precise**, for example: *"to detect when you enter and leave your gym."* A vague description is the #1 cause of location rejections.
- **Always-on background location** triggers extra review scrutiny.

---

## 8. Distribution

| Method | Cap | Review | Notes |
|---|---|---|---|
| **TestFlight external link** | Up to 10,000 testers | Lighter beta review (~1 day) | The link expires after 90 days, then you regenerate it. **Recommended for friends.** |
| TestFlight internal | 100 people | None | Testers must be in your App Store Connect org |
| Ad Hoc | 100 device UDIDs | None | Painful UDID management |
| Diawi IPA | — | None | Expires in 7 days without re-signing, and the UX is hostile |

**Ladder:** TestFlight for friends, then the App Store when it's polished.

---

## 9. Build Order (14 steps)

1. **Data model:** ActivityType, VisitState, Gym, Zone, Visit, ZoneEvent.
2. **Container:** the SwiftData `ModelContainer` with an encrypted (`.complete`) store.
3. **LocationService:** the CLLocationManager wrapper plus a test double.
4. **ActivityInferenceService:** CoreMotion plus a test double.
5. **AnalyticsService:** the local append-only buffer plus a test double.
6. **SyncProvider:** a no-op stub plus a test double.
7. **AppState:** the state machine and single mutator of VisitState.
8. **HomeScreen:** the barcode on check-in and the check-out button.
9. **ConfigScreen:** the map pin and radius slider.
10. **StatsScreen:** analytics, heatmap, and personal bests.
11. **RootView plus the permission gate** (LocationPermissionView).
12. **Visit corrections:** editable history, explicit warnings, duplicate deletion, validation, and recalculated statistics.
13. **Membership card capture:** camera scan, image import, review, local storage, and image fallback.
14. **App Store prep:** Info.plist strings, the privacy label, icons, and TestFlight.

**Stickiness items ship first:** the check-out reveal, the streak freeze, and the empty-state projection.

---

## 10. Open Questions

- What's the best way to measure the geofence radius (walk the perimeter, or estimate on the map)?
- Multi-gym support?
- Budget for beacon hardware?
- A trademark check on the app name.
- How to handle the phone dying mid-session (recovery flow in sequences.md).
- When the heading signal is high-confidence, should the app check out immediately or wait for confirmation?

---

## 11. Files Created This Session

There were 19 files in total, about 15 KB of Swift plus specs.

**Swift**

| File | Purpose |
|---|---|
| `ActivityType.swift` | Extensible raw-string enum |
| `VisitState.swift` | `checkedOut` / `checkedIn` |
| `Gym.swift` | SwiftData model |
| `Zone.swift` | SwiftData model |
| `Visit.swift` | SwiftData model, computed duration |
| `ZoneEvent.swift` | SwiftData model |
| `Container.swift` | ModelContainer with `.complete` file protection |
| `LocationService.swift` | Protocol + CLLocationManager impl + test double |
| `ActivityInferenceService.swift` | Protocol + CoreMotion impl + test double |
| `AnalyticsService.swift` | Protocol + local buffer + test double |
| `SyncProvider.swift` | Protocol + no-op + test double |
| `AppState.swift` | (4.5 KB) The **single mutator** of VisitState, and the state machine |
| `HomeScreen.swift` | Barcode (zoom, rotate, brightness) and the check-out button |
| `ConfigScreen.swift` | Long-press pin and radius slider |
| `StatsScreen.swift` | Analytics views |
| `RootView.swift` | Root navigation and the permission gate |
| `LocationPermissionView.swift` | (2.8 KB) Handles notDetermined, whileUsing, denied, restricted, and authorizedAlways, and re-checks on foreground |
| `CheckOutRevealView.swift` | (3.1 KB) Staggered spring animation: duration, then personal best trophy, then streak, then insight line |
| `Reveal.swift` | Computes insights from history |

**Specs**
- `gym_tracker_spec.md`: v0.4, 252 lines.
- `gym_tracker_stickiness_requirements.md`: 73 lines.
- `architecture.md`.
- `sequences.md`: 6 Mermaid diagrams covering check-in, check-out, the low-confidence zone prompt, phone-dies recovery, manual overrides, and gym-pin config.

---

## 12. Known Issue & Mitigation

**Issue:** the sandbox file system resets between voice-mode turns on iPhone, which destroys the files.

**Mitigations:**
- A **git repo**, with the user making commits through Xcode source control.
- **Re-emitting full file contents** into the chat transcript as a backup.
- The **spec files** serve as the rebuild anchor, and this master file is the top-level anchor.

**Status:** the user is at the gym now and will review on a MacBook later, rebuilding with another Grok instance.

---

## 13. Tech Stack

- **SwiftUI**
- **SwiftData**
- **CoreLocation**: `CLLocationManager` region monitoring plus heading.
- **CoreMotion**: `CMMotionActivityManager`.
- Optional: **HealthKit** (opt-in workout write), **App Intents** (Siri "check in"), and **UserNotifications**.
- **iOS 17+**

---

## 14. Reference Skeletons (reconstructed from the spec, not the originals)

### 14.1 Enums
```swift
enum ActivityType: String, Codable, CaseIterable {
    case inclineWalk = "incline_walk"
    case farmerWalk  = "farmer_walk"
    case cycling, weights, other
    init(raw: String) { self = ActivityType(rawValue: raw) ?? .other }
}

enum VisitState: String, Codable { case checkedOut, checkedIn }

enum ZoneEventSource: String, Codable { case inferred, confirmed, voice }
```

### 14.2 Models
```swift
import SwiftData
import Foundation

@Model final class Gym {
    @Attribute(.unique) var id: UUID
    var name: String
    var latitude: Double
    var longitude: Double
    var radiusMeters: Double
    init(id: UUID = UUID(), name: String, latitude: Double, longitude: Double, radiusMeters: Double = 65) {
        self.id = id; self.name = name; self.latitude = latitude
        self.longitude = longitude; self.radiusMeters = radiusMeters
    }
}

@Model final class Zone {
    @Attribute(.unique) var id: UUID
    var gymId: UUID
    var name: String
    var beaconUUID: UUID?   // future
    init(id: UUID = UUID(), gymId: UUID, name: String) {
        self.id = id; self.gymId = gymId; self.name = name
    }
}

@Model final class Visit {
    @Attribute(.unique) var id: UUID
    var gymId: UUID
    var checkInTime: Date
    var checkOutTime: Date?
    var streakDay: Int
    var duration: TimeInterval? { checkOutTime.map { $0.timeIntervalSince(checkInTime) } }
    init(id: UUID = UUID(), gymId: UUID, checkInTime: Date = .now, streakDay: Int = 0) {
        self.id = id; self.gymId = gymId; self.checkInTime = checkInTime; self.streakDay = streakDay
    }
}

@Model final class ZoneEvent {
    @Attribute(.unique) var id: UUID
    var visitId: UUID
    var zoneId: UUID
    var activityTypeRaw: String          // raw string => no migrations
    var startTime: Date
    var endTime: Date?
    var confidence: Double
    var sourceRaw: String
    var activityType: ActivityType { ActivityType(raw: activityTypeRaw) }
    init(visitId: UUID, zoneId: UUID, activity: ActivityType, start: Date = .now,
         confidence: Double, source: ZoneEventSource) {
        self.id = UUID(); self.visitId = visitId; self.zoneId = zoneId
        self.activityTypeRaw = activity.rawValue; self.startTime = start
        self.confidence = confidence; self.sourceRaw = source.rawValue
    }
}

@Model final class AnalyticsEvent {   // append-only
    var timestamp: Date
    var eventName: String
    var payload: Data                  // JSON-encoded [String: String]
    init(eventName: String, payload: [String: String]) {
        self.timestamp = .now; self.eventName = eventName
        self.payload = (try? JSONEncoder().encode(payload)) ?? Data()
    }
}
```

### 14.3 Container (encrypted store)
```swift
enum Container {
    static func make() throws -> ModelContainer {
        let schema = Schema([Gym.self, Zone.self, Visit.self, ZoneEvent.self, AnalyticsEvent.self])
        let url = URL.applicationSupportDirectory.appending(path: "GymTracker.store")
        try FileManager.default.createDirectory(at: .applicationSupportDirectory, withIntermediateDirectories: true)
        // The store must be writable for background location events after first unlock.
        let protection = FileProtectionType.completeUntilFirstUserAuthentication
        try FileManager.default.setAttributes([.protectionKey: protection],
                                              ofItemAtPath: URL.applicationSupportDirectory.path)
        for suffix in ["", "-wal", "-shm"] {
            let path = url.path + suffix
            if FileManager.default.fileExists(atPath: path) {
                try FileManager.default.setAttributes([.protectionKey: protection], ofItemAtPath: path)
            }
        }
        let config = ModelConfiguration(schema: schema, url: url)
        let container = try ModelContainer(for: schema, configurations: config)
        // Repeat for sidecars created while opening the store.
        for suffix in ["", "-wal", "-shm"] {
            let path = url.path + suffix
            if FileManager.default.fileExists(atPath: path) {
                try FileManager.default.setAttributes([.protectionKey: protection], ofItemAtPath: path)
            }
        }
        return container
    }
}
```
Do not silently replace a failed on-disk store with an in-memory store. Show a storage error and stop check-ins until the saved store can be opened. Surface failed check-in and check-out saves to the user.

### 14.4 Seams
```swift
protocol SyncProvider { func push() async; func pull() async }
struct NoOpSyncProvider: SyncProvider { func push() async {}; func pull() async {} }

protocol AnalyticsService { func log(_ name: String, _ payload: [String: String]) }
// Future: func purge(olderThan days: Int)  -> one function + where-clause, no migration

enum RegionEvent { case entered, exited }
protocol LocationService: AnyObject {
    var onRegionEvent: ((RegionEvent) -> Void)? { get set }
    var onHeading: ((Double, Double) -> Void)? { get set }   // heading, accuracy (debug only)
    func startMonitoring(gym: Gym)
    func stopMonitoring()
}

protocol ActivityInferenceService {
    func currentGuess() async -> (ActivityType, confidence: Double)
}
```

### 14.5 AppState state machine (the single mutator)
```swift
@Observable final class AppState {
    private(set) var visitState: VisitState = .checkedOut
    private(set) var openVisit: Visit?
    var pendingReveal: Reveal?

    private let context: ModelContext
    private let location: LocationService
    private let analytics: AnalyticsService
    private let sync: SyncProvider

    init(context: ModelContext, location: LocationService,
         analytics: AnalyticsService, sync: SyncProvider) {
        self.context = context; self.location = location
        self.analytics = analytics; self.sync = sync
        restoreOpenVisit()   // phone-dies recovery
        location.onRegionEvent = { [weak self] in self?.handle($0) }
        location.onHeading = { [weak self] h, acc in
            self?.analytics.log("heading_debug", ["h": "\(h)", "acc": "\(acc)"]) // never decides
        }
    }

    func handle(_ event: RegionEvent) {
        switch (event, openVisit) {
        case (.entered, nil):  checkIn(source: "geofence")
        case (.exited, .some): checkOut(source: "geofence")
        case (.exited, nil):   analytics.log("phantom_exit_ignored", [:])   // phantom guard
        case (.entered, .some): break
        }
    }

    func checkIn(source: String) {
        guard openVisit == nil, let gym = currentGym() else { return }
        let v = Visit(gymId: gym.id, streakDay: computeStreakDay())
        context.insert(v); try? context.save()
        openVisit = v; visitState = .checkedIn
        analytics.log("check_in", ["source": source])
    }

    func checkOut(source: String) {
        guard let v = openVisit else { return }
        v.checkOutTime = .now; try? context.save()
        pendingReveal = Reveal.compute(for: v, history: allVisits())
        openVisit = nil; visitState = .checkedOut
        analytics.log("check_out", ["source": source])
    }

    // helpers: restoreOpenVisit(), currentGym(), allVisits(), computeStreakDay() (with 1 monthly freeze)
}
```

### 14.6 Reveal (insight computation)
Reveal holds the duration, an `isPersonalBest` flag, the streak count, and one insight string. The candidate insights are:
- the longest session ever,
- the longest session for that weekday ("your longest Tuesday ever"),
- the earliest check-in ever,
- the Nth visit this month.

Pick the most notable one. `CheckOutRevealView` animates these items in order with staggered `.spring` delays: duration, then trophy, then streak, then insight.

### 14.7 Info.plist keys
- `NSLocationWhenInUseUsageDescription`: "Used to detect when you enter and leave your gym."
- `NSLocationAlwaysAndWhenInUseUsageDescription`: "Used to detect when you enter and leave your gym, even when the app is closed, so check-out happens automatically."
- `NSMotionUsageDescription`: "Used to tell cardio from lifting so your workout log fills itself in."
- (Optional) `NSHealthUpdateUsageDescription`: "Saves your gym session duration to Apple Health if you turn it on."
- `UIBackgroundModes`: `location` (only if needed beyond region monitoring; region monitoring works without it).

---

## 15. Rebuild Checklist for a New Grok Instance (MacBook)

1. Create an Xcode project: iOS App, SwiftUI, SwiftData, iOS 17 minimum. Enable git (Xcode Source Control).
2. Add the capabilities: Data Protection (with protection compatible with background location writes), Background Modes (Location updates, if used), HealthKit (optional), and Siri / App Intents.
3. Follow **Section 9 build order**, using Section 14 as scaffolding and Sections 2–6 as requirements.
4. Write the test doubles for all four protocols, then unit-test the AppState transition table (Section 2.3).
5. Ship the stickiness items first: the reveal, the streak freeze, and the projection.
6. Run a dark mode audit, then CSV export, then the Info.plist strings, then TestFlight external link distribution.
7. **Commit after every step** to survive file-system resets (Section 12).
