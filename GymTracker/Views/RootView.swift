//
//  RootView.swift
//  GymTracker
//
//  App entry point + root navigation + permission gate.
//  (The @main App lives here so the project stays at exactly 19 Swift files.)
//
//  Gate order: location permission → gym pin setup → tabs (Home / Stats / Gym).
//  Apple-only (SwiftUI / SwiftData).
//

import SwiftUI
import SwiftData
import UserNotifications

@main
struct GymTrackerApp: App {
    private let container: ModelContainer?
    @State private var appState: AppState?
    private let storageError: String?
    private let notificationRouter = BarcodeNotificationRouter()

    init() {
        UNUserNotificationCenter.current().delegate = notificationRouter
        do {
            let container = try Container.make()
            self.container = container
            self.storageError = nil
            let context = container.mainContext
            _appState = State(initialValue: AppState(
                context: context,
                location: CoreLocationService(),
                inference: CoreMotionActivityInference(),
                analytics: SwiftDataAnalyticsService(context: context),
                sync: NoOpSyncProvider()))
        } catch {
            // Never present an in-memory database as saved visit history.
            self.container = nil
            self.storageError = error.localizedDescription
            _appState = State(initialValue: nil)
        }
    }

    var body: some Scene {
        WindowGroup {
            if let container, let appState {
                RootView()
                    .environment(appState)
                    .modelContainer(container)
            } else {
                ContentUnavailableView("Visit history unavailable",
                                       systemImage: "externaldrive.badge.exclamationmark",
                                       description: Text("Could not open saved visits. Unlock your phone and reopen the app. \(storageError ?? "Unknown storage error")"))
            }
        }
    }
}

@MainActor
struct RootView: View {
    @Environment(AppState.self) private var app
    @Environment(\.scenePhase) private var scenePhase
    @State private var learnMode = LearnModeRecorder()

    /// Foreground check-in works with While Using; manual mode covers denied access.
    private var passesPermissionGate: Bool {
        app.authState == .authorizedAlways || app.authState == .whileUsing
            || (app.manualModeAccepted && app.authState.canUseManualMode)
    }

    var body: some View {
        Group {
            if !passesPermissionGate {
                LocationPermissionView()
            } else if app.gym == nil {
                ConfigScreen()
            } else {
                TabView {
                    HomeScreen()
                        .tabItem { Label("Check in", systemImage: "barcode") }
                    StatsScreen()
                        .tabItem { Label("Stats", systemImage: "chart.bar.fill") }
                    ConfigScreen()
                        .tabItem { Label("Gym", systemImage: "mappin.and.ellipse") }
                    ScansScreen()
                        .tabItem { Label("Scans", systemImage: "dot.radiowaves.left.and.right") }
                }
            }
        }
        .animation(.default, value: passesPermissionGate)
        .environment(learnMode)
        .alert("Visit storage error", isPresented: Binding(
            get: { app.persistenceError != nil },
            set: { if !$0 { app.persistenceError = nil } })) {
            Button("OK", role: .cancel) { app.persistenceError = nil }
        } message: {
            Text(app.persistenceError ?? "Please try again.")
        }
        .sheet(isPresented: Binding(get: { app.showBarcode },
                                    set: { app.showBarcode = $0 })) {
            BarcodeAccessView()
        }
        .onAppear {
            app.onVisitClosed = { learnMode.stop(reason: "visit_ended") }
            if scenePhase == .active {
                app.setAppActive(true)
                app.configureBarcodeReminder()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            LearnModeLog.logger.info("scene_changed active=\(phase == .active) learn_active=\(learnMode.activeSessionID != nil)")
            app.setAppActive(phase == .active)
            if phase == .active {
                learnMode.refreshActiveSteps()
                app.refreshAuthorization()
                app.restoreOpenVisit()   // phone-dies / relaunch recovery
                app.configureBarcodeReminder()
            }
        }
        .onChange(of: app.visitState) { _, state in
            if state == .checkedOut { learnMode.stop(reason: "visit_ended") }
        }
    }
}

/// Routes a tapped arrival notification to the barcode, even after a cold launch.
private final class BarcodeNotificationRouter: NSObject, UNUserNotificationCenterDelegate {
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse) async {
        guard response.notification.request.identifier == "gym-barcode-reminder" else { return }
        await MainActor.run {
            AppState.shared?.showBarcode = true
        }
    }
}
