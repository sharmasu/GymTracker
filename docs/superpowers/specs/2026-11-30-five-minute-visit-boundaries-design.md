# Five-minute automatic visit boundaries

Status: **Implemented in code; awaiting user confirmation.** Xcode build passed, active Xcode test plan: 0 total, and standalone suite: 105 passed, 0 failed. Physical background timing, actual automotive classification, and the prior missed exit are unverified because the iPhone was unavailable to Xcode.

## Intent

An opted-in user should check in after five minutes inside the saved gym area without tapping the button. An open visit should end after five minutes outside. A high-confidence automotive classification can end it sooner, but only when the phone is also known to be outside. Manual buttons remain available.

## Existing behavior and evidence

- Current check-in waits ten minutes and starts only after foreground region confirmation.
- Current exit callback checks out immediately. Foregrounding with an open visit does not request current region state, so a missed exit callback can leave the visit open indefinitely. Today's iPhone cannot be inspected from Xcode, so the cause of its missing exit callback is unknown. User confirmed Location permission is Always.
- Core Location may deliver region events late; Core Motion activity is an estimate and its flags can overlap. No exact five-minute background deadline can be promised.

## Approach

Use existing Core Location region monitoring with persisted pending entry/exit times. Revalidate region state at deadlines when the process runs and when the app next becomes active. Query recent Core Motion activity after outside evidence; high-confidence automotive can accelerate check-out. If motion is absent or uncertain, the five-minute outside rule applies. Do not treat driving alone as departure. This uses no new device or dependency and preserves visit data.

## Diagnostics and acceptance

Log region callbacks, authorization state, pending deadlines, motion classification, decisions, and save failures without coordinates or identifiers. Keep logs until user confirms physical behavior. Unit tests cover five-minute timing, cancellation, duplicate callbacks, and driving acceleration requiring outside evidence. Build and run project tests and standalone suite. Physical gym exit and background timing remain pending user confirmation.
