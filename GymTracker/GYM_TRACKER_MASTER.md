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
- After the phone is reported outside, start the configured 1–30 minute wait (five minutes by default). Automatically close an open visit only after that wait **and** high-confidence Core Motion automotive evidence since the outside report. An outside report alone or driving alone never checks out. iOS may delay reports or suspend the timer, so the app reconciles when it next runs. The manual button always remains available.
- A **manual check-out button** is always available.

### 2.3 In/out state machine
`VisitState` tracks whether a session is open.

| Event | Open visit? | Action |
|---|---|---|
| Region entry | No | If delayed auto check-in is enabled, begin a pending check-in using the configured wait after confirming the phone is inside the gym region. Otherwise, keep manual check-in available. |
| Region exit | Yes | Start a pending check-out using the configured wait; close only when high-confidence driving corroborates the outside report after the wait. |
| Region exit | No | **Silently ignore** (phantom guard) |
| Region entry | Yes | No-op (already in) |

- The **compass heading** is logged as a *debug confidence signal only* and is **never the decision driver**. Indoor metal and concrete ruin compass accuracy.
- `AppState` is the **single mutator** of `VisitState`.
- An open visit takes precedence over a pending automatic check-in. Manual check-in or leaving the gym cancels the pending timer.
- Foregrounding the app rechecks the current region even when a visit is open, so a missed exit callback cannot leave the visit open indefinitely. An inside report cancels pending check-out.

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
- **Day-of-week heatmap:** “When you go” counts each local calendar day with a check-in once, including when multiple visits or brief accidental check-in/check-out cycles were saved that day. Keep individual visits in history and CSV export. The monthly visit count still counts saved visit records.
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
- For multiple closed visits at the same gym on one local calendar day, offer **Merge visits** in that day's history. The user selects at least two visits and reviews the combined time span, notes, activities, and Learn Mode reports before an explicit confirmation. Keep the earliest visit's stable ID; move activity events and Learn Mode reports to it, retain all visit notes with time labels, and remove only the selected source visits. Reject open visits and visits from another gym or day. Do not automatically merge a later, separate workout. This merge capability is implemented in code and awaits user confirmation; the other visit correction controls above remain pending.

### 2.9 Nearby-gym barcode reminder (implemented in the app; device verification pending)
- Monitor a separate arrival area around the saved gym (250 m) and offer a local notification: **"Near your gym — tap to show your membership barcode."** Tapping it opens the app directly to the barcode, even if a geofence check-in already happened. Keep the barcode available while checked in.
- Request notification permission and respect a denial. Update the reminder when the gym pin changes. Show the barcode without requiring a check-in action, but offer an optional **Check in** button if no visit is open.
- iOS may wake the app in the background for a geofence, but it cannot bring the app to the foreground without a user tap. Arrival timing is approximate and may be delayed; the barcode remains available by opening the app manually.
- A normal front-desk scanner sends its result to the gym's system, not this app. Do not claim that a scan automatically checks the user in. Delayed automatic check-in and the manual **Check in** button remain the ways to log attendance. Scanner-confirmed check-in would require an integration with the gym's access system.

### 2.10 Membership card capture (requested; not yet implemented)
- Let the user scan a physical membership card with the camera or choose a card image from Photos or Files. Detect supported barcodes or QR codes and, when possible, read a printed membership number; let the user review and correct the extracted value before saving it. Preserve the code's symbology when rendering a replacement barcode; a Code 128 image cannot stand in for every QR or other barcode.
- If a card cannot be decoded, let the user keep and display its image as a local fallback. Explain that a photo may not work with every front-desk scanner. Keep manual number entry available.
- Store the captured value or image only on device with appropriate file protection; allow replacing or deleting it. Camera and photo access are requested only when used.

### 2.11 Delayed automatic check-in (implemented in code; awaiting user confirmation)
- Offer an automatic check-in setting in Gym setup; default it on when no preference has been saved and preserve an explicit off choice. Provide separate 1–30 minute check-in and check-out waits, both defaulting to five minutes. Changing a wait cancels and restarts its pending boundary decision. With automatic check-in off, check-in is manual. Automatic outside-and-driving check-out remains available for an open visit.
- When Core Location confirms the phone is inside its geofence, begin one countdown using the configured wait, including for a delivered background region event. Repeated inside reports must not restart it. Show the expected check-in time on the check-in screen. iOS does not guarantee a wake exactly at the deadline.
- While Using location permission is sufficient to start the countdown from an inside report while the app is active. Always permission additionally supports background region delivery and system relaunch. Do not promise background arrival detection with While Using permission.
- If the phone is still inside at or after the deadline and no visit has opened, create one visit with its check-in time set to the countdown start. A manual check-in, geofence exit, disabling the setting, or an open visit cancels the pending check-in. Never create a duplicate visit.
- The pending countdown start is saved locally and restored after process relaunch. Background location callbacks and execution can be delayed, so the check-in may be saved after the configured deadline. Confirm on a physical iPhone before calling the feature complete.
- Home shows whether Core Location last reported the phone inside or outside the saved gym boundary, or whether the state is still unknown. A manual button check-in while the boundary is outside or unknown requests one current location fix. If the fix is at most 30 seconds old, accurate within 50 m, and within 250 m of the existing gym pin, save it as the new gym center and restart monitoring; otherwise keep the existing pin and explain why. Do not let an automatic or shake check-in recalibrate the pin. Keep coordinate-free calibration outcome logs until the user confirms this works at the gym.

### 2.11a Shake to check in (implemented in code; awaiting user confirmation)
- On the checked-out Home screen, a completed device shake invokes the same manual check-in path as the **Check in** button. Save the visit with check-in source `shake`; the existing visit state machine must prevent duplicates.
- Handle the system UIKit shake event only while the app is active and Home is visible. Do not shake to check out, start an activity, or act from other tabs or a modal screen. Keep the Check in button available; automatic check-in status takes precedence over a shake hint on Home.
- Listen for UIKit's iOS 17-compatible shake event and, while the checked-out Home screen is active, use Core Motion's gravity-free acceleration as a fallback when another view owns the first responder. Require repeated alternating motion so a single jolt does not check in. Stop sensor updates when Home is hidden, a modal appears, the app becomes inactive, or a visit opens. It does not run in the background. Verify detection on a physical iPhone before marking the gesture complete.
- Until the user confirms shake check-in on a physical iPhone, keep temporary `ShakeCheckIn` diagnostic logs for listener readiness, motion candidates and recognition, eligibility decisions, and check-in save outcomes. Remove only these temporary feature logs after explicit confirmation.

### 2.12 Custom exercise catalog and routines (requested; design pending)
- Seed a customizable list of common activities, including treadmill walking or running, cycling, rowing, weight lifting, farmer walks, stretching, and other user-defined activities. Let people add, rename, and retire activities without losing past logs.
- Let a person save reusable routines and quickly record what they actually completed during a visit. Support simple duration entries; timed stages with speed and incline for treadmill routines; and sets with weight, reps, and optional rest for lifting. Users may change individual stages or sets when logging a visit.
- Keep routine entry fast: start from a template, duplicate a stage or set, and provide sensible previous values. Detailed interaction design remains to be agreed with the user.
- Add an iOS 17-compatible, on-device plain-English workout draft flow. Preserve the original description, extract explicit duration, interval, incline change, equipment, and weight values into editable fields, and show unfilled values instead of inventing them. For a ramp-up/ramp-down treadmill description, a missing maximum incline or unclear use of remaining minutes must be resolved before generating a complete stage schedule. Link a saved template to a named position when the user chooses one; keep it distinct from a completed activity log.

### 2.13 Named gym positions and activity suggestions (implemented in code; visit activity flow confirmed)
- In **Gym → Positions & tracking**, manage an unlimited per-gym list of named areas or machines. Add, rename, and retire positions without deleting past activity events. A position may have a usual activity from the current activity catalog; routine links follow the separate routine-catalog feature in §2.12.
- The app-level **Preferred position method** offers **Manual** (default), **Scan machine code**, and **Suggest a position**, in that order. Manual selection remains available in every mode. This setting is separate from the existing manual check-out/location-permission setting.
- On position setup, optionally associate an existing machine barcode or QR payload with a position. Scanning fills the editor's code field; the user must name the position and tap **Save position** before it is stored. Keep Save visible while editing and clearly label a newly scanned code as pending save. On each later visit, scanning that code selects the same position; the first scan alone cannot locate it on future visits. Detect duplicate payloads and require a user choice rather than assigning the wrong machine. A moved machine keeps its code association; an area without a code uses the recent/all positions list.
- While checked in, Home shows a **Current activity** card below the visit timer. The user can choose a recent/all position, scan a code, or request a suggestion. After selecting a position, show an activity suggestion and its reason, with **Start activity** and **Change activity** actions. Starting records a `ZoneEvent` with the position's stable ID and begins its timer. Pause, finish, switching positions, and visit check-out close the active segment; resuming starts a new segment. No suggestion silently records exercise.
- Rank suggestions from confirmed prior logs: same position on the same weekday, then the same position on other days, then the position's usual activity. Use deterministic tie-breaking and show the basis for each suggestion. Keep old events with unrelated zone IDs intact but exclude them from position learning.
- In **Suggest a position** mode, after a configurable suggestion delay (default 5 minutes after check-in), repeated same-weekday visit history may prompt the user to confirm a likely position and activity. Core Motion may inform the activity choice after a position is selected; it does not locate the phone at an indoor machine. Label the position as a suggestion, not detected indoor presence. The delay is not a physical-zone dwell measurement. If evidence is weak or tied, show no prompt. Suggestions occur while the app is open; do not promise background timing. Logs from the current visit do not count as prior-visit evidence.
- GPS geofencing identifies arrival at the gym but cannot identify an indoor machine. No new gym hardware is assumed. Existing machine codes, manual choice, and history-based prompts are the supported methods. Keep saved visits and positions local and intact across app updates.
- **Stats → Review visits and activities → visit** shows the visit's saved activity segments with activity, named position, start/end time, and duration. Retired positions retain their names; a legacy event with no matching position is labeled unknown.

### 2.13a Learn Mode (implemented in code; awaiting user confirmation)
- While a visit is open, the user may opt into Learn Mode from Home. Persist actual Core Location callbacks and cumulative Core Motion step updates with their timestamps, including updates delivered while the app is backgrounded or the phone is locked. iOS controls delivery; there is no guaranteed three-second interval. Keep the location background mode active only during the session. If location access is unavailable, retain step evidence and explain that no path can be drawn. Keep sessions in a separate protected local JSON file so the visit database needs no schema migration.
- Indoor GPS cannot resolve foot-scale treadmill motion or reliably trace an indoor track. After at least 15 minutes and 500 cumulative steps, report a tentative walking pattern without claiming treadmill versus track; otherwise show that evidence is insufficient or inconclusive. Show update count, step count, and how many location fixes meet the accuracy gate. **View evidence path** draws only reliable fixes on the gym map, separates long gaps, and explains when no reliable trail exists. It is available in the Learn Mode report and visit history. Do not silently create activity events from a guess. After stopping Learn Mode, the user can choose a named position and activity to create a confirmed event for the captured period; reject overlap with an already recorded activity.
- Stats provides a direct Learn Mode history list, including saved reports from past visits, so evidence and interpretations remain visible after leaving the gym.
- Stop collection when Learn Mode is off or the visit ends. Do not stop solely because the app becomes inactive. If the process restarts, mark an unfinished session interrupted. Keep collected data local, linked to its visit, and accessible for review; preserve saved visits through app updates. Record lifecycle, sample quality, inference, and persistence diagnostics until the user confirms the feature works.

### 2.13b Gym machine identification (FTMS implemented in code; awaiting user confirmation; NFC provisioning pending)
- In **Gym → Find gym machines**, scan nearby Bluetooth Fitness Machine Service (FTMS, `0x1826`) advertisements on demand. Verify the service and data characteristics before labeling a treadmill, bike, rower, or other machine. Show signal strength as approximate and never claim an indoor map coordinate from it. Do not control equipment.
- **Inspect machine** reads the FTMS Fitness Machine Feature flags (`0x2ACC`) and, when offered, Device Information manufacturer (`0x2A29`) and model (`0x2A24`). Keep its local Bluetooth connection while the machine screen is open so capture can reuse it; release another machine's connection before inspecting a different one, and disconnect on leaving the screen. Show the advertised name, reported manufacturer/model, machine type, measurement capabilities, available data streams, training/machine status, and presence of range/control characteristics. Mark missing or unreadable fields **Not reported** or **unavailable**. Feature flags describe what the machine says it can provide; they are not live exercise samples. The basic inspection does not read a serial number or write to the control point. The Core Bluetooth identifier used for a saved link is assigned by this iPhone, so it is not a manufacturer serial number and may change after device reset or Bluetooth changes. Keep inspection diagnostics until the user confirms this works on the gym machine.
- **Capture live FTMS data** performs an explicit foreground capture for one selected machine. Save each capture request and any connection, discovery, timeout, or Bluetooth failure before live capture begins; then save the latest advertisement fields, every discovered FTMS and Device Information characteristic with its service and properties, read and subscription requests, each value delivered, subscription outcomes, and disconnects. Store timestamps, characteristic UUIDs, raw value bytes as hex, readable standard names, and decoded feature flags in an append-only local log. Readable Device Information can include a machine serial number; keep it on the iPhone and never write identifiers or values into OS diagnostic logs. Do not send FTMS control commands. The user stops capture explicitly; leaving the machine screen also disconnects. Keep saved captures accessible later from **Saved FTMS captures**, including when the machine is offline. A machine may provide no workout notifications while idle, may reject a read or subscription, and iOS does not promise continuous capture after the app is backgrounded. Keep new diagnostics until the user confirms capture works on Woodway4389.
- While capture is active, show the latest 100 saved communication events on the machine screen as they arrive, with timestamp, event, characteristic, detail, and raw bytes when present. Show connection and verification events too, and leave the live list visible after capture stops. **Saved FTMS captures** retains the full record. The live view is implemented in code and awaits a Woodway4389 device check.
- **Dedicated Live FTMS screen (Implemented in code; awaiting user confirmation):** Open a full-screen view immediately after **Capture live FTMS data** is tapped from Gym machines or **Scans → machine block → Identify machine → Capture and view live FTMS data**. Also offer an **Open live FTMS screen** action for an existing capture. Show connection state, last update, speed, incline, machine session distance, average speed, elapsed time, elevation gain, heart rate availability, and the latest 100 capture events. Tapping an event or **Raw data** shows its timestamp, characteristic, details, and original hex; **Stop capture** ends the notification session, while **Done** returns to machine discovery. Offer a persistent **Metric / Miles / mph** switch that converts displayed speed, distance, and elevation in live and saved FTMS summaries without changing raw packets; incline, time, and heart rate keep their own units. A short Woodway packet that advertises heart rate and metabolic equivalent without those bytes must not be presented as a pulse; show its trailing timer as inferred and warn that pace and calories are untrusted. The raw log remains available in saved captures. Local build and standalone tests pass; navigation, unit changes, and receiving new events still need an iPhone check near the machine.
- Save an `ftms_capture_tapped` event to the existing local analytics database before trying to create the FTMS capture file or connect, so a failed file write or early exit can still be diagnosed. Do not put machine values in that event. Keep it until the user confirms capture works.
- GymKit pairing with Apple's Fitness app or Apple Watch can save machine workout data to Health, but it is a separate path from Bluetooth FTMS inspection. This app does not use a GymKit machine-query API. Any later HealthKit import needs explicit user authorization, appropriate entitlement, and separate validation; it cannot be assumed to identify a specific Woodway machine.
- On supported iPhones with NFC-enabled signing, **Read NFC tag** starts a close-range NDEF text or URL read. NFC cannot list nearby machines, and a proprietary gym tag may be unreadable. Show the payload for review before saving a link. Never log its contents. With the current Personal Team, this control is disabled so the app remains installable for Learn Mode and FTMS checks.
- Link a verified FTMS device or readable NFC tag to a stable named position in local storage. A later saved link can select that position during an open visit; selecting it does not record exercise. The user starts the activity on Home. A moved or reset machine may require relinking. NFC Tag Reading requires a provisioning team that supports its entitlement. To enable it, attach `GymTracker/GymTracker.entitlements` as `CODE_SIGN_ENTITLEMENTS` and add `NFC_ENABLED` to Swift Active Compilation Conditions for the build configuration used with that team.
- While verifying FTMS, show a spinner on the selected machine and a connection/discovery status. End a stalled verification after 20 seconds with a retry option. Show a separate spinner while saving the machine-to-position link locally, then show success or a recoverable error. FTMS has no generic command to light a machine's connection indicator; do not claim its hardware indicator is on after saving a local link. Model-specific behavior needs a documented machine protocol and device verification.
- **Scans → Past machine interactions → machine** combines saved app analytics and FTMS capture records in one timestamped timeline, with each row labeled App or Bluetooth. An analytics-only interaction explains that no Bluetooth records were saved; earlier missing Bluetooth communication cannot be reconstructed. The person can share that machine's saved timeline as text, including raw capture detail when present. This is **Implemented in code; awaiting user confirmation** on the iPhone.
- Repeated capture for the same machine uses the local connection already open during that machine screen. A capture requested during inspection of the same machine joins that inspection; an already active capture stays active. The app still makes a local Core Bluetooth connection when a peripheral is only connected by another app, as Core Bluetooth requires. The top of the machine screen and the saved machine log show the treadmill reading count, latest belt speed, and machine distance counter ahead of the raw event list. This is **Implemented in code; awaiting user confirmation** on the gym iPhone.
- **Gym → Find gym machines → Saved FTMS captures** displays the latest advertised machine name saved in each capture, even when no nearby scan is active. If the capture never recorded a name, use the existing machine-ID fallback. This is **Implemented in code; awaiting user confirmation** on the iPhone.

### 2.13c User-controlled support report (implemented in code; awaiting user confirmation)
- **Stats → Share diagnostic report** lets the person select the last seven days or all saved history, prepare a JSON file, and choose a destination through the iOS share sheet, including Mail or Messages when available. The app does not send the report automatically.
- The report includes saved app event names and approved diagnostic fields, visit times, recorded activity types and timing, FTMS event stages and byte counts, and Learn Mode summary counts. Export-only visit and machine aliases allow events to be correlated. It excludes membership cards, notes, exact locations, persistent visit and machine identifiers, machine details, and raw Bluetooth values. A machine-specific text share is a separate explicit choice and can contain raw FTMS records.
- Preparation errors are visible without altering saved data. Keep temporary `SupportExport` readiness, request, input-count, preparation, and failure diagnostics until the user confirms the feature works on their device. Only persisted records are included; transient OSLog messages are not part of the JSON report.

### 2.13.1 Pending visit countdowns and notes
- When automatic check-in has a known pending deadline, show a live minutes-and-seconds countdown on Home beside the manual Check in action. When an open visit has a pending outside check-out, show the same countdown and explain that driving evidence is required after it reaches zero. Clear each indicator when the pending boundary is canceled or the visit changes. iOS may deliver geofence events or resume the app after the deadline, so the display is an estimate based on observed evidence.
- Persist a local `checkout_trace` diagnostic for every checkout request, including manual actions. For automatic checkout, record the region exit or outside report, countdown start and cancellation, deadline check, driving result, and save outcome with the stable visit ID and source. Keep timestamps and the configured deadline; omit exact coordinates and note text. Keep these diagnostics until the user confirms checkout works at the gym. If the analytics store cannot save a record, report that failure in OSLog.
- Beside the pending check-in countdown, say that automatic check-in is due when it ends if the phone remains inside, and offer **Check in** now. When no countdown exists, explain whether automatic check-in is off, location permission is missing, or the app is waiting for an inside report; with While Using permission, explain that the app needs to be open for arrival detection. Direct the user to check the saved gym pin if they are already there. Beside the pending check-out countdown, offer **Check out** now or wait for automatic check-out after the outside wait and driving detection. Shake remains supported only for check-in but is not the primary Home instruction.
- Allow a private plain-text note on each visit and each recorded activity segment. Edit the visit note during an open visit or later in visit history; edit the active segment note on Home or any segment note in history. Explicit Save persists locally and reports failures. Existing visits and events start with no note.

### 2.14 Private workout insights (requested; design pending)
- Explore on-device suggestions such as likely routine for today, expected session length, recently used weights or treadmill stages, and unusual gaps in a routine. Show why each suggestion was made and let the user correct it.
- Begin with rules based on saved data; assess Core ML only if a measurable benefit appears. Apple Foundation Models require newer supported systems and devices, so any later model-based feature needs an iOS 17-compatible fallback. Keep workout data local unless the user explicitly chooses a different privacy design.

### Implementation Status (2026-11-30)

This snapshot is based on source review and a successful Xcode build. **Implemented in code** does not mean a geofence, notification, Siri action, or scanner has been verified on a physical device. Keep this table updated as work is completed.

2026-12-01 boundary and FTMS diagnostic update: Xcode build passed; active GymTracker test plan reported 0 total, 0 passed, 0 failed (no test target available); `Tests/run_tests.sh` passed 114, failed 0. The physical iPhone was unavailable through device tools, and the supplied Photos attachment could not be read, so the prior gym events and Woodway4389 live stream remain unverified. No saved app data or app container was reset.

2026-12-01 checkout diagnostic update: checkout decisions now write durable `checkout_trace` events to the existing local analytics store and mirror each stage to OSLog. Xcode build passed; the active test plan contained 0 tests, and the standalone suite passed 115 with 0 failures. The new logging remains awaiting a physical gym check; building does not install this version on the iPhone.

2026-12-01 automatic check-in display update: an unset preference now enables automatic check-in while an explicit off setting remains off. Home shows the running inside countdown or the setting, permission, or inside-report state preventing it; the shake hint no longer replaces this status. Xcode build passed; the active GymTracker test plan contained 0 tests (0 passed, 0 failed); the standalone suite passed 116 with 0 failures. Physical boundary detection and timing remain awaiting user confirmation, and this build has not been installed on the iPhone.

2026-12-01 “When you go” update: the weekday chart now counts distinct local gym days so near-duplicate and separate same-day visits contribute only one day. Xcode build passed; the active GymTracker test plan contained 0 tests (0 passed, 0 failed); the standalone suite passed 117 with 0 failures. Xcode launched the updated app on the selected physical iPhone. The user still needs to confirm the displayed chart against actual history.

2026-12-01 gym boundary indicator and pin calibration update: Home displays the last reported inside/outside/unknown boundary state. A manual check-in can replace an unrecognized gym center with a fresh, accurate nearby fix, with a visible result and coordinate-free diagnostic event. Xcode build passed; the active GymTracker test plan contained 0 tests (0 passed, 0 failed); the standalone suite passed 118 with 0 failures. Xcode launched the app on the selected physical iPhone. Physical boundary and calibration behavior awaits user confirmation.

2026-12-01 visit merge and live FTMS display update: A read-only copy of the iPhone store showed four visits today: 07:25–07:33, 07:40–07:53, 08:38–08:52, and 10:38–10:39. A dry run of merging only the first three would retain the first ID and span 07:25:58–08:52:15, with two visit notes and one Learn Mode report. No phone records were merged. The FTMS machine screen now displays the latest 100 saved events during capture; the saved capture remains complete. Both features are **Implemented in code; awaiting user confirmation**. Xcode build passed and launched on the selected physical iPhone; the active GymTracker test plan contained 0 tests (0 passed, 0 failed), and the standalone suite passed 122 tests with 0 failures. The physical merge confirmation and Woodway4389 stream still need an iPhone check.

2026-12-01 FTMS tap diagnostic update: A read-only copy of the connected iPhone's Application Support directory contained no `FTMSCapture.jsonl`; the prior Xcode console launch had expired, so no saved FTMS capture request or Bluetooth callback from the reported attempt could be inspected. The machine's blue indicator alone does not prove that a live FTMS value was delivered. The capture button now records a separate local `ftms_capture_tapped` event before capture-file or Bluetooth work. Xcode build passed and launched on the selected physical iPhone; the active GymTracker test plan contained 0 tests (0 passed, 0 failed), and the standalone suite passed 123 tests with 0 failures. This diagnostic is **Implemented in code; awaiting user confirmation** and a new Woodway attempt.

2026-12-01 FTMS end-to-end trace update: After a further connected-iPhone read-only check found no `FTMSCapture.jsonl` and no `ftms_capture_tapped` analytics row, capture now records a visible and durable `capture_button_tapped` event before Bluetooth work. The log follows connection requests and callbacks, service and characteristic discovery, inspection reads and values, capture subscriptions and values, failures, disconnection, and stop. If the JSONL file cannot be written, the in-memory live view shows the failed event and error code, and the app cancels the connection. The machine row shows capture status beside the live feed, and the Saved FTMS captures list refreshes on tap. **Implemented in code; awaiting user confirmation** on Woodway4389. Xcode build passed and the updated app launched on the selected physical iPhone; the active Xcode plan ran 0 tests (0 passed, 0 failed). `Tests/run_tests.sh` could not compile because its source paths and `Tests/main.swift` are absent in this checkout; 0 standalone tests ran. No existing phone data was reset.

2026-12-01 FTMS follow-up diagnosis: A read-only iPhone snapshot after the reported Woodway4390 attempt contained seven `ftms_capture_tapped` analytics events between 16:41 and 16:44 local time, but no `FTMSCapture.jsonl` file. The supplied image path was inaccessible; a read-only screenshot of the phone's Photos display showed the **Saved FTMS captures** history screen with “No captured FTMS records yet.” That screen loads saved history once and is not the live communication view. The remaining cause between the tap and first JSONL record is not yet established. The machine history link now stays disabled through verification and capture, and the button records `ftms_capture_immediate_result` with the first in-memory event plus any file-write error domain and code in SwiftData, so the next attempt is diagnosable even if the JSONL file is absent. The history screen labels itself as saved history. **Implemented in code; awaiting user confirmation** on Woodway4390. Xcode build passed, and the updated app launched on the selected physical iPhone. The active Xcode test plan ran 0 tests (0 passed, 0 failed); a code snippet confirmed the error-domain and code payload. `Tests/run_tests.sh` ran 0 tests because its source paths and `Tests/main.swift` are absent in this checkout. The read-only temporary database and screenshot copies were removed.

2026-12-01 FTMS log screen update: The machine log screen now shows this machine's `ftms_capture_tapped` and `ftms_capture_immediate_result` SwiftData analytics events as they are inserted, including timestamps and non-identifier payload fields. It also appends live FTMS communication records while open and shows current scanner status. The screen opens as a sheet so viewing it during capture does not stop the scanner. **Implemented in code; awaiting user confirmation** on Woodway4390. Xcode build passed; active test plan: 0 total, 0 passed, 0 failed; standalone suite: 123 passed, 0 failed. The screen's live behavior and Bluetooth communication still require a physical Woodway check. NFC identification remains disabled in the default Personal Team build because the required entitlement is unavailable.

2026-12-01 automatic check-in diagnosis: A read-only iPhone preference snapshot showed `autoCheckInEnabled=true` and no pending check-in countdown. A fresh app launch on the connected iPhone logged `authorization=whileUsing` and `action=cancelEntry`; the automatic entry decision requires Always Location even when the boundary indicator can show inside. The user needs to grant Always in iOS Settings, then confirm a physical gym arrival starts the countdown. No visit or app preference was changed; the temporary preference copy was removed.

2026-12-02 foreground automatic check-in change: While Using authorization now passes the app permission gate, starts region monitoring, and permits an inside report to begin the check-in countdown while the app is active. Always remains the route for reliable background arrival delivery and system relaunch. Home and Gym setup explain the difference. Temporary `check_in_location_ready`, `region_state`, `check_in_pending`, `pending_boundaries_saved`, and auto-delay save outcome logs remain until the user confirms the behavior on the phone. **Implemented in code; awaiting user confirmation** at the gym. Xcode build passed; the active Xcode test plan ran 0 tests (0 passed, 0 failed); the standalone suite passed 128 tests with 0 failures. The updated app launched on the connected iPhone and logged `check_in_location_ready authorization=authorizedAlways` followed by an outside state; no app data was reset. A physical While Using arrival and countdown have not yet been observed.

| Feature | Status | Remaining work or verification |
|---|---|---|
| Membership barcode from a typed number; zoom, rotate, brightness | Implemented in code | Verify scanning at the actual front desk. |
| Scan a physical card or import its image | **Not implemented** | Add camera/Photos/Files flows, code detection, review, local image fallback, and correct symbology rendering. |
| Nearby-gym notification that opens the barcode when tapped | Implemented in code; device test pending | Verify notification permission, arrival timing, and tap-through on a real iPhone. iOS cannot open the app in the foreground by itself. |
| Detect that the front-desk scanner accepted a barcode | **Not implemented; gym integration required** | The scanner sends its result to the gym system. Continue to use geofence or manual check-in unless that system offers an integration. |
| Gym map pin and 50–80 m radius | Implemented in code | Verify map interaction and saved coordinates on device. |
| Configurable automatic check-out with driving evidence | Implemented in code; awaiting user confirmation | An open visit and outside state start the configured 1–30 minute wait. After the wait, high-confidence automotive evidence is also required; outside alone no longer closes a visit. A read-only iPhone container inspection confirmed three manual check-ins followed by `auto_outside` checkouts on December 1. The saved pin has a 65 m radius, while Learn Mode samples during the reported gym period were 96–148 m from it. Exact old Core Location callbacks were not stored. Physical geofence, driving, and checkout timing still need a gym check. |
| Durable checkout decision logging | Implemented in code; awaiting user confirmation | `checkout_trace` records region evidence, countdown transitions, driving results, checkout requests, and save outcomes with visit identity. The records stay local; verify their sequence after a physical gym visit. |
| Configurable automatic check-in | Implemented in code; awaiting user confirmation | Entry or inside state starts a persisted countdown using the configured 1–30 minute wait. Automatic check-in defaults on when no preference exists and respects an explicit off choice. While Using permission now permits the countdown while the app is active; Always remains necessary for reliable background arrival detection and system relaunch. Home shows the countdown or why it has not started. The standalone core suite passed 128/128 including active/inactive permission cases. Physical foreground arrival and background timing still need an iPhone gym check. |
| Gym boundary indicator and manual pin calibration | Implemented in code; awaiting user confirmation | Home shows the last inside, outside, or unknown region report. A manual check-in while outside or unknown may reset the saved gym center from a fresh accurate fix within 250 m; otherwise the original pin stays. Confirm boundary and pin behavior on the physical iPhone. |
| Shake to check in | Implemented in code; awaiting user confirmation | User reported the original UIKit-only listener missed a physical shake. Added a Core Motion fallback limited to active checked-out Home. Xcode build passed; active test plan: 0 total, 0 passed, 0 failed; standalone core suite: 84 passed, 0 failed, including eligibility and deliberate-motion rejection cases. Simulator showed the Home button and shake hint. Recheck shake recognition and saved source `shake` on a physical iPhone; button remains available. |
| Custom activities and reusable routines | **Not implemented; design pending** | Agree on the routine and logging interface. |
| Plain-English workout drafts | Implemented in code; awaiting user confirmation | Gym draft editor extracts explicit duration, interval, incline changes, equipment, and weight; unknown values stay blank. Simulator confirmed extraction, save, and reopening a 60-minute incline draft. Xcode build passed; active test plan: 0 total, 0 passed, 0 failed; standalone suite: 92 passed, 0 failed. User device review pending. |
| Recorded activity history | Implemented in code; awaiting user confirmation | Stats links to visit details with saved activity segments, position names, and durations. Simulator showed three prior recorded activities at Treadmill 3. Xcode build passed; active test plan: 0 total, 0 passed, 0 failed; standalone suite: 92 passed, 0 failed. User device review pending. |
| Background Learn Mode and evidence path | Implemented in code; awaiting user confirmation | Actual location and step events persist across background/lock when iOS delivers them; report shows a reliable-fix path or an empty state. Stats now links directly to all saved Learn Mode reports, even after the visit ends. Simulator opened three existing reports and displayed their evidence and suggestions; the updated iPhone launch loaded three sessions. Xcode build passed; active test plan: 0 total, 0 passed, 0 failed; standalone suite: 127 passed, 0 failed. Physical lock-screen duration, step reconciliation, and path quality require an iPhone check. |
| FTMS machine identification, inspection, and live capture | Implemented in code; awaiting user confirmation | A read-only check of the connected iPhone on December 2 found five `ftms_capture_immediate_result` entries with `no_live_event` between 07:19 and 07:23, and no `FTMSCapture.jsonl` in Application Support. In the installed capture path, this strongly indicates the scanner rejected the request at its busy guard before Bluetooth connection or file logging; there is no evidence that the machine failed to emit data. Capture now returns an explicit busy reason to analytics and shows a visible status. Scans links to past interactions, including analytics-only attempts outside the gym. Each history shows saved communication and analytics, a cautious connection/subscription/value outcome, and a user-initiated text export. Simulator confirmed navigation and the empty saved-log state. Xcode build passed and launched on the connected iPhone; active test plan: 0 total, 0 passed, 0 failed; standalone suite: 127 passed, 0 failed. Physical capture on a running Woodway still needs a new iPhone check. |
| Past machine interaction timeline | Implemented in code; awaiting user confirmation | Scans history now merges saved app events and saved Bluetooth records in a labeled, timestamped timeline. An analytics-only attempt explicitly explains why Bluetooth logs are absent. A machine timeline can be shared as text. Xcode build passed; active test plan: 0 total, 0 passed, 0 failed; standalone suite: 130 passed, 0 failed. Simulator opened Machine history but had no saved interactions to display. Confirm populated rows on the user's iPhone; old missing Bluetooth records cannot be recovered. |
| FTMS connection reuse and visible treadmill readings | Implemented in code; awaiting user confirmation | A read-only December 2 iPhone capture showed 154 saved records across two successful captures of one treadmill, including 40 `2ACD` values, followed by two analytics-only `capture_rejected_inspection_busy` attempts. Capture now reuses an open local connection or joins inspection of the same machine, retains that connection until the machine screen closes, and shows decoded treadmill reading counts and latest speed/distance above the raw logs. Xcode build passed; active test plan: 0 total, 0 passed, 0 failed; standalone suite: 132 passed, 0 failed. Confirm connection reuse and visible live values during a new physical capture. |
| Saved FTMS capture machine names | Implemented in code; awaiting user confirmation | The iPhone's saved capture contains an advertised `Woodway4392` name, but the old saved-capture list consulted only the current scan and therefore fell back to the Bluetooth ID outside the gym. The list now uses names parsed from saved records. Xcode build passed and the app launched on the connected iPhone; active Xcode test plan: 0 total, 0 passed, 0 failed; standalone suite: 133 passed, 0 failed. Confirm the name in Gym → Find gym machines → Saved FTMS captures on the user's iPhone. |
| User-controlled support JSON report | Implemented in code; awaiting user confirmation | Stats provides a last-seven-days or all-history JSON export through the iOS share sheet. It correlates saved app, visit, activity, FTMS, and Learn Mode evidence using export-only aliases while omitting cards, notes, coordinates, persistent identifiers, and raw FTMS values. Xcode build passed; active test plan: 0 total, 0 passed, 0 failed; standalone suite: 130 passed, 0 failed. Simulator prepared a report with 46 app events, 2 visits, 4 activities, 0 FTMS events, and 3 Learn Mode sessions, and displayed `gymtracker_diagnostics.json` in the iOS share sheet. Verify Mail or Messages attachment on device; the report does not include transient OSLog output. |
| Numbered FTMS machine layout and physical identification | Implemented in code; awaiting user confirmation | Scans tab shows a saved, adjustable row-and-column grid plus nearby unassigned FTMS signals. The user explicitly assigns one detected Bluetooth device to a block, can label it, watch its live data for confirmation, and remove or move an assignment. The grid distinguishes detected, receiving data, not detected, and unassigned; it does not infer vacancy or location from RSSI. Assignments stay in a separate local file; NFC matching still needs a supported entitlement and readable tag. Simulator confirmed the tab, 2×2 grid, assignment sheet, dismissal, and scrolling to the capture link. Bluetooth discovery, assignment persistence in the app, and physical Woodway mapping still need the user's iPhone at the gym. Xcode build passed; active test plan: 0 total, 0 passed, 0 failed; standalone suite: 125 passed, 0 failed. |
| Machine progress, visit countdowns, and notes | Implemented in code; awaiting user confirmation | FTMS verification and local link saving now show progress; verification has a 20-second timeout and retry. Home shows pending auto check-in/check-out countdowns. Visits and activity segments have locally saved notes editable during an open visit or in history. Xcode build passed; active Xcode test plan: 0 total, 0 passed, 0 failed; standalone suite: 106 passed, 0 failed. Simulator reopened the existing store, saved and displayed a visit note and a recorded activity note, then confirmed both after relaunch. Simulator has no FTMS device or geofence boundary, so physical progress and countdown timing need an iPhone check. Machine-side indicator control requires a model-specific protocol. |
| NFC tag identification | Code implemented; provisioning pending | NDEF reader and position linking are implemented and the entitlement file is ready. The current Personal Team cannot sign NFC Tag Reading, so the default iPhone build disables this control. Enable the entitlement and `NFC_ENABLED` with a supported development team, then verify a physical tag. |
| Named gym positions and day-of-week activity suggestions | Implemented in code; visit activity flow confirmed by user | Xcode build passed; active test plan: 0 total, 0 passed, 0 failed; standalone core suite: 81 passed, 0 failed. Simulator confirmed setup, manual check-in, Start/Pause/Resume/Finish and the corrected current-visit wording. After a report that a scanned position disappeared, the editor now keeps Save visible and labels scanned codes as pending save. Xcode build passed; simulator confirmed a named position with a manually entered code persists after relaunch. The user's iPhone was unavailable to Xcode, and physical camera scanning still needs a device check. Earlier first-opening simulator crashes after install remain unexplained; the latest editor/save/relaunch check did not crash. |
| On-device workout intelligence | **Not implemented; design pending** | Agree on privacy and which insights are useful. |
| Edit check-in/check-out times and delete accidental visits | **Not implemented** | Add history editing, explicit warnings, validation, deletion of related zone events, and recalculation of derived data. |
| Merge same-day visits | Implemented in code; awaiting user confirmation | History offers a selection and confirmation flow for closed visits at one gym on the same local day. The selected visits' activities, notes, and Learn Mode reports are preserved under the earliest visit. Today's first three visits were previewed read-only; no phone records were merged. Confirm the preview and result on iPhone before treating this as complete. |
| Core Motion activity guess and one-tap correction | **Partial** | A single broad guess occurs at check-in; ongoing activity segments are not detected or closed. |
| Bluetooth/Wi-Fi zone positioning and automatic zone events | **Not implemented** | Add zone setup, proximity detection, and real zone IDs. |
| Voice activity input | **Not implemented** | Add the voice capture flow; the `voice` source enum alone is insufficient. |
| Monthly analytics, weekday heatmap, personal bests, streak with monthly freeze, checkout reveal, projection | Implemented in code; awaiting user confirmation | “When you go” now counts distinct local gym days rather than raw visit records. Verify its displayed counts against saved visits on the iPhone. Monthly “Visits” still counts saved visit records. |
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
- `NSLocationWhenInUseUsageDescription`: describes gym arrival and optional Learn Mode location collection while the screen is open or locked.
- `NSLocationAlwaysAndWhenInUseUsageDescription`: "Used to detect when you enter and leave your gym, even when the app is closed, so check-out happens automatically."
- `NSMotionUsageDescription`: "Used to recognize a shake for check-in, suggest activity, and collect optional Learn Mode step patterns."
- `NSBluetoothAlwaysUsageDescription`: explains optional FTMS machine discovery.
- `NFCReaderUsageDescription`: explains optional close-range NDEF machine tag reading.
- (Optional) `NSHealthUpdateUsageDescription`: "Saves your gym session duration to Apple Health if you turn it on."
- `UIBackgroundModes`: `location` for an explicitly started Learn Mode session.

---

## 15. Rebuild Checklist for a New Grok Instance (MacBook)

1. Create an Xcode project: iOS App, SwiftUI, SwiftData, iOS 17 minimum. Enable git (Xcode Source Control).
2. Add the capabilities: Data Protection (with protection compatible with background location writes), Background Modes (Location updates, if used), HealthKit (optional), and Siri / App Intents.
3. Follow **Section 9 build order**, using Section 14 as scaffolding and Sections 2–6 as requirements.
4. Write the test doubles for all four protocols, then unit-test the AppState transition table (Section 2.3).
5. Ship the stickiness items first: the reveal, the streak freeze, and the projection.
6. Run a dark mode audit, then CSV export, then the Info.plist strings, then TestFlight external link distribution.
7. **Commit after every step** to survive file-system resets (Section 12).
