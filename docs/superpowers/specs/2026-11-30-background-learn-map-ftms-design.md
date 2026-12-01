# Background Learn Mode, Evidence Map, and FTMS Discovery

Status: **Learn Mode and FTMS implemented in code; awaiting user confirmation. NFC code implemented; provisioning pending.** iPhone and simulator builds passed, the active Xcode test plan has 0 tests, and the standalone suite passed 100/100 tests. Simulator navigation showed the machine screen and the Learn Mode map's no-reliable-trail state. Physical background collection and FTMS discovery remain unverified. The current Personal Team cannot provision NFC Tag Reading, so the default build disables NFC; a supported team must attach the included entitlement and enable `NFC_ENABLED` before a physical tag check.

## Intent

Keep an explicitly started Learn Mode session running when the iPhone locks or GymTracker leaves the screen. Let the user inspect collected evidence visually. Discover nearby Fitness Machine Service (FTMS) machines and associate a chosen machine with a stable named gym position.

## Existing behavior and constraints

- Learn Mode currently stops as soon as the scene becomes inactive. Its three-second Swift task is a foreground timer, and each snapshot reuses the latest Core Location fix with age and accuracy metadata.
- The Gym tab's MapKit map shows the gym entrance and geofence. It does not have an indoor floor plan or machine coordinates.
- BLE proximity and signal strength cannot place a machine at a reliable point on that map. Indoor GPS also cannot trace treadmill movement a few feet at a time.
- Support iOS 17, SwiftUI, Core Location, Core Motion, MapKit, and Core Bluetooth with no third-party dependency. Preserve visits, positions, and previously saved Learn Mode sessions.

## Approaches

1. **Proposed: continuous location-event evidence, outdoor evidence map, and an FTMS machine list.** Enable background location only during an opt-in Learn Mode session. Store actual location events with their timestamps and accuracy, plus step evidence; show an outdoor map trail only for reliable fixes, with an explicit uncertainty/empty state. Scan for nearby FTMS advertisements on demand, confirm the service on connection, show machine type when supported characteristics identify it, and let the user link the peripheral to a named position. This works without gym owner equipment changes and avoids claiming indoor coordinates. The outdoor map is the proposed default, pending the user's map choice.
2. **Floor-plan editor and manual machine markers.** A user imports a floor plan and manually places positions and chosen FTMS machines. This provides a more useful indoor picture but needs image import, calibration/zoom, marker editing, and durable image storage. It still cannot automatically place the user from GPS or BLE.
3. **Keep foreground sampling and only add a map.** This is simpler and cheaper on battery but does not solve the phone-lock issue.

The user approved one collection approach using real Core Location updates in both app states and cumulative step evidence, plus an evidence path and FTMS discovery. The existing gym map is the implementation default; no indoor machine pin is inferred. The user additionally requested NFC support, implemented as a deliberate tap-to-identify action for readable NDEF tags, never a nearby NFC list.

## Proposed behavior

### Background Learn Mode

- Starting Learn Mode is an explicit action during an open visit. The app explains that background location uses battery and the iOS location indicator. Stopping Learn Mode or checking out ends the collection.
- Add the Location updates background mode and set `allowsBackgroundLocationUpdates` while a session is active, after starting standard updates in the foreground. Do not stop solely because the app becomes inactive. If location permission is unavailable, collect available steps and explain that no path can be drawn.
- Remove the three-second snapshot loop. In both foreground and background, persist genuine Core Location callbacks when delivered; iOS controls delivery. Preserve each callback's actual time and accuracy; delayed delivery does not make its original fix stale. Persist pedometer callbacks as separate cumulative step evidence so treadmill activity is still represented when the phone's coordinates do not change. Query historical steps on return/stop to fill gaps where possible. Update the walking-pattern calculation to use session duration and the maximum cumulative step count, including out-of-order reconciliation. The interface shows number of real fixes, step evidence, and gaps, without a three-second sample promise.
- If the process is terminated or authorization is revoked, mark the session interrupted on next launch instead of silently claiming continuous tracking. No background collection after the user stops or the visit ends.

### Evidence picture

- Add a **View evidence path** action to every Learn Mode report. Fit the camera to reliable samples. Draw a time-ordered trail and start/end markers only where reported accuracy meets the quality gate; avoid drawing lines across long gaps. Give the user fix times, gap count, and step summary beside the map.
- If indoor fixes are too poor, show the gym map centered on the saved gym pin with a clear **No reliable trail** explanation. Do not render inaccurate samples as a treadmill loop, track ellipse, or machine position.
- The report remains available from visit history. Existing session JSON stays readable; new optional metadata must decode older sessions.

### FTMS machine discovery

- Put **Nearby FTMS machines** below the Gym map and in Positions & tracking. Scanning starts only after the user opens that screen and stops when it closes. Ask for Bluetooth access with a purpose string in Info.plist.
- Scan for the adopted Fitness Machine Service UUID `0x1826`; show discovered name (or `Unnamed machine`), approximate signal strength, and connection state. Explain that some machines are hidden until activated and that signal strength is not a map coordinate.
- On selection, connect and discover `0x1826` and its characteristics. Label a machine as treadmill, bike, rower, or other only when its FTMS data characteristic supports that label. Do not send control-point commands or start/stop equipment.
- Let the user associate the verified peripheral identifier with an existing named position or create a new position. Keep that association in a local store keyed by position ID, so the SwiftData position schema does not need migration. A peripheral identifier can change after machine reset or phone pairing changes; provide a relink action. A discovered device is not assumed to be the user's current workout until they choose it.
- The Gym map may show a list card for nearby machines, but no machine pins without a user-supplied indoor location.

### NFC machine identification

- Add a **Tap machine NFC tag** action beside FTMS discovery. Start a Core NFC NDEF reader session only when the user taps it and only on supported iPhones. Explain that this reads a tag at close range; it cannot list nearby NFC equipment.
- Accept a readable NDEF text or URI payload as an opaque machine identifier. Show the payload to the user before linking it to a named position. Do not assume a tag exposes FTMS, workout telemetry, or an indoor location. Unsupported or empty tags show a clear error.
- Save the selected tag identifier in a separate local association keyed by the stable position ID. Avoid storing it in logs. The same tag on a later visit finds its linked position; duplicate associations require the user to choose, and scan alone never records an activity.
- Add the NFC usage description and tag-reading entitlement required by Core NFC. Because the current Personal Team cannot sign the entitlement, preserve the reader code and entitlement file, disable NFC in this build with a visible explanation, and keep the rest of the app installable. A supported team enables the entitlement and `NFC_ENABLED` Swift compilation condition before NFC device validation.

## Evidence and acceptance

- Unit tests cover session continuity across foreground/background state changes, accuracy filtering and gap handling for map segments, FTMS characteristic classification, NFC payload normalization, association persistence, and old-session decoding.
- Simulator checks cover report navigation, empty/poor-fix map state, permission messaging, and machine-list empty state. Xcode build, active test plan, and `Tests/run_tests.sh` must pass.
- A physical iPhone gym check is required for lock-screen tracking duration, background delivery, Bluetooth permission, real machine discovery, and reconnect behavior. Until the user confirms these, mark each feature `Implemented in code; awaiting user confirmation` and keep feature diagnostics without logging coordinates or BLE identifiers.
