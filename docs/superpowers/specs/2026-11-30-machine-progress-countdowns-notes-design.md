# Machine progress, visit countdowns, and notes

Status: Implemented in code; awaiting user confirmation.

## Intent

Make machine verification and linking visibly responsive, show pending automatic visit boundaries on Home, and allow notes on a visit and its individual recorded activity segments. Keep existing gym data intact and all notes local.

## Approach

- FTMS verification: show progress on the selected machine, stop waiting with a recoverable failure after a timeout, and distinguish verified FTMS from a saved local position link. Save the link off the main actor with a progress indicator and clear success or failure feedback.
- Machine indicator: FTMS does not define a generic command to light a machine's pairing indicator. Report Bluetooth verification in the app. A physical indicator may react to a live connection on some models, but this app cannot promise it without a documented model-specific interface. Do not send unverified control commands to exercise equipment.
- Visit boundaries: show a live minutes-and-seconds countdown only while the app has a pending inside check-in or outside check-out. Keep the manual buttons. Explain that iOS may deliver a geofence event late; the countdown is based on the event time the app knows.
- Notes: add optional local plain-text notes to `Visit` and `ZoneEvent`. Let the user edit a visit note from Home or history, and an activity segment note from Home while active or from recorded activity history. Explicit Save persists changes and reports errors. An activity segment is the requested individual task.

## Constraints and evidence

- iOS 17, existing SwiftData container and CoreBluetooth code, no new dependency or project-file edit.
- No fabricated pairing success: FTMS verification is a temporary Bluetooth connection; saving a position link is a separate local operation.
- Preserve existing visits when adding optional note fields. Logs stay until user acceptance.
