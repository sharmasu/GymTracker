# GymTracker — Screen Index (ASCII mockups)

All mockups live in `mockups/`. Each one is a phone frame about 40 columns wide, with notes on the right that point back to the SwiftUI code.

| File | Screen / state | What it shows |
|---|---|---|
| `mockups/home_checked_out.txt` | HomeScreen, checked out | The membership barcode card (pinch to zoom 1–4x), Rotate / Reset / Bright controls, the manual **Check in** button, the auto-checkout caption, the tab bar, plus rotated and empty variants. |
| `mockups/home_checked_in.txt` | HomeScreen, checked in | The check-in time, a live `HH:MM:SS` duration ticker, a low-confidence activity chip (Yes / Change), the **Check out** button, and the 3-hour "still inside?" variant. |
| `mockups/config_screen.txt` | ConfigScreen | A map with the long-press pin and its radius circle, compass and location controls, name field, 50–80 m radius slider, membership number, Apple Health opt-in, and **Save gym**. |
| `mockups/stats_screen.txt` | StatsScreen | The streak with a freeze indicator, the first-check-in projection, the monthly rollup (visits, hours, average), the day-of-week heatmap, personal bests, CSV export, and the empty state. |
| `mockups/permission_not_determined.txt` | LocationPermissionView, notDetermined | The first-launch explainer, the **Allow location** button (asks for When-In-Use first), and the system prompt text. |
| `mockups/permission_while_using.txt` | LocationPermissionView, whileUsing | Why "Always" is needed, **Allow "Always"** (falls back to Settings), and the "Continue with manual check-out" option. |
| `mockups/permission_denied.txt` | LocationPermissionView, denied | "Location is off", the **Open Settings** deep link, and "Use manual check-in". |
| `mockups/permission_restricted.txt` | LocationPermissionView, restricted | A Screen Time / MDM restriction with only the manual-mode path, plus a note on the 5th state (authorizedAlways). |
| `mockups/checkout_reveal_stages.txt` | CheckOutRevealView | The four staggered spring stages (duration, then PB trophy, then streak, then insight + Done), with timings and the insight priority list. |
