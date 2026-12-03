//
//  LocationPermissionView.swift
//  GymTracker
//
//  Permission gate. Handles all five authorization states and re-checks
//  whenever the app returns to the foreground (e.g. after visiting Settings).
//    notDetermined    → explain, then ask When-In-Use (iOS requires this first)
//    whileUsing       → foreground check-in is ready; Always remains optional for background arrivals
//    denied           → deep-link to Settings; offer manual mode
//    restricted       → can't be changed by the user (MDM / Screen Time); manual mode
//    authorizedAlways → confirmation; RootView moves on automatically
//  Apple-only (SwiftUI / UIKit).
//

import SwiftUI
import UIKit

@MainActor
struct LocationPermissionView: View {
    @Environment(AppState.self) private var app
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(spacing: 24) {
            Spacer()
            Image(systemName: content.icon)
                .font(.system(size: 64))
                .foregroundStyle(content.tint)
                .symbolRenderingMode(.hierarchical)
            Text(content.title)
                .font(.title2.bold())
                .multilineTextAlignment(.center)
            Text(content.body)
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Spacer()
            actions
            Label("Your location never leaves this phone.", systemImage: "lock.fill")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(24)
        .onAppear { app.refreshAuthorization() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { app.refreshAuthorization() }
        }
    }

    // MARK: Per-state content

    private struct Content {
        let icon: String
        let tint: Color
        let title: String
        let body: String
    }

    private var content: Content {
        switch app.authState {
        case .notDetermined:
            return Content(icon: "location.circle", tint: .blue,
                           title: "Check in and out automatically",
                           body: "GymTracker uses your location to detect when you enter and leave your gym. Nothing else.")
        case .whileUsing:
            return Content(icon: "location.circle.fill", tint: .green,
                           title: "Foreground check-in is ready",
                           body: "Keep GymTracker open to detect your arrival. Choose \"Always\" later if you want reliable background arrival detection and automatic check-out.")
        case .denied:
            return Content(icon: "location.slash", tint: .red,
                           title: "Location is off for GymTracker",
                           body: "Turn it on in Settings → GymTracker → Location → Always. Or keep going and tap check in/out yourself.")
        case .restricted:
            return Content(icon: "lock.shield", tint: .gray,
                           title: "Location is restricted on this device",
                           body: "Screen Time or a device profile blocks location for apps. You can still use GymTracker with manual check-in and check-out.")
        case .authorizedAlways:
            return Content(icon: "checkmark.circle.fill", tint: .green,
                           title: "You're all set",
                           body: "GymTracker will notice when you arrive and leave.")
        }
    }

    @ViewBuilder
    private var actions: some View {
        switch app.authState {
        case .notDetermined:
            primary("Allow location") { app.requestLocationPermission() }
        case .whileUsing:
            primary("Enable background arrivals") {
                app.requestLocationPermission()   // iOS shows the upgrade prompt once...
                openSettingsIfStillWhileUsing()   // ...after that, only Settings works
            }
            secondary("Continue with foreground check-in") { app.manualModeAccepted = true }
        case .denied:
            primary("Open Settings") { openSettings() }
            secondary("Use manual check-in") { app.manualModeAccepted = true }
        case .restricted:
            primary("Use manual check-in") { app.manualModeAccepted = true }
        case .authorizedAlways:
            ProgressView()
        }
    }

    private func primary(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.headline).frame(maxWidth: .infinity, minHeight: 50)
        }
        .buttonStyle(.borderedProminent)
    }

    private func secondary(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action).buttonStyle(.borderless)
    }

    private func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
    }

    private func openSettingsIfStillWhileUsing() {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            if app.authState == .whileUsing { openSettings() }
        }
    }
}
