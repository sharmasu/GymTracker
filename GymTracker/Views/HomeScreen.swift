//
//  HomeScreen.swift
//  GymTracker
//
//  FR-S4 progressive disclosure: one primary action per state.
//    • Checked out → membership barcode (pinch-zoom, rotate, brightness boost)
//      + manual "Check in" fallback.
//    • Checked in  → live duration ticker + manual "Check out".
//  FR-S7: the core loop completes in < 10 s on a bad day.
//  Apple-only (SwiftUI / UIKit / CoreImage).
//

import SwiftUI
import UIKit
import CoreImage
import CoreImage.CIFilterBuiltins

@MainActor
struct HomeScreen: View {
    @Environment(AppState.self) private var app
    private var buildLabel: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
        return "Version \(version) (\(build))"
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if app.gym != nil {
                    GymBoundaryIndicator()
                        .padding(.horizontal)
                        .padding(.top, 8)
                }
                Group {
                    if app.visitState == .checkedIn, let visit = app.openVisit {
                        ScrollView {
                            CheckedInPanel(checkIn: visit.checkInTime)
                        }
                    } else {
                        CheckedOutPanel(showsCheckInButton: true)
                    }
                }
                .padding()

                Text(buildLabel)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 4)
            }
            .navigationTitle(app.gym?.name ?? "GymTracker")
            .navigationBarTitleDisplayMode(.inline)
        }
        .sheet(item: Binding(get: { app.pendingReveal },
                             set: { app.pendingReveal = $0 })) { reveal in
            CheckOutRevealView(reveal: reveal)
                .presentationDetents([.medium, .large])
        }
    }
}

@MainActor
private struct GymBoundaryIndicator: View {
    @Environment(AppState.self) private var app

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            switch app.gymBoundaryState {
            case .inside:
                Label("Inside saved gym boundary", systemImage: "location.circle.fill")
                    .foregroundStyle(.green)
            case .outside:
                Label("Outside saved gym boundary", systemImage: "location.slash.circle")
                    .foregroundStyle(.orange)
            case .unknown:
                Label(app.authState == .authorizedAlways || app.authState == .whileUsing
                      ? "Gym boundary: waiting for location"
                      : "Gym boundary: location permission needed for automatic check-in",
                      systemImage: "location.circle")
                    .foregroundStyle(.secondary)
            }
            if let message = app.pinCalibrationMessage {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .font(.footnote)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 10))
    }
}
// MARK: - Barcode access

@MainActor
struct BarcodeAccessView: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                CheckedOutPanel(showsCheckInButton: false)
                    .padding()
                if app.visitState == .checkedOut {
                    Button("Check in") {
                        app.checkIn(source: "manual")
                        dismiss()
                    }
                    .font(.headline)
                    .buttonStyle(.borderedProminent)
                    .padding()
                }
            }
            .navigationTitle("Membership card")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
// MARK: - Checked out: barcode

@MainActor
private struct CheckedOutPanel: View {
    @Environment(AppState.self) private var app
    @Environment(\.scenePhase) private var scenePhase
    let showsCheckInButton: Bool

    @State private var zoom: CGFloat = 1
    @GestureState private var pinch: CGFloat = 1
    @State private var rotation: Double = 0
    @State private var brightnessBoost = false
    @State private var savedBrightness: CGFloat?
    @State private var showingCards = false
    @State private var isVisible = false

    var body: some View {
        VStack(spacing: 20) {
            Text("Show this at the front desk")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            barcodeCard
                .frame(maxWidth: .infinity, minHeight: 180)

            HStack(spacing: 12) {
                Button { withAnimation(.snappy) { rotation = (rotation + 90).truncatingRemainder(dividingBy: 360) } } label: {
                    Label("Rotate", systemImage: "rotate.right")
                }
                Button { withAnimation(.snappy) { zoom = 1; rotation = 0 } } label: {
                    Label("Reset", systemImage: "arrow.counterclockwise")
                }
                Toggle(isOn: $brightnessBoost) {
                    Label("Bright", systemImage: brightnessBoost ? "sun.max.fill" : "sun.max")
                }
                .toggleStyle(.button)
            }
            .buttonStyle(.bordered)
            .labelStyle(.titleAndIcon)
            .font(.footnote)

            Spacer()

            if showsCheckInButton {
                if let deadline = app.autoCheckInDeadline {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        VStack(spacing: 4) {
                            Label(BoundaryCountdown.remainingSeconds(until: deadline, at: context.date) > 0
                                  ? "Automatic check-in in \(BoundaryCountdown.label(until: deadline, at: context.date))"
                                  : "Confirming gym location for check-in", systemImage: "timer")
                                .monospacedDigit()
                            Text("You are inside the gym area. Check-in is due when the countdown ends if you remain inside. Tap Check in to start now.")
                        }
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    }
                }
                Button {
                    app.checkIn(source: "manual")
                } label: {
                    Text("Check in")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 50)
                }
                .buttonStyle(.borderedProminent)
                .disabled(app.gym == nil)

                if app.autoCheckInDeadline == nil, app.gym != nil {
                    if !app.autoCheckInEnabled {
                        Label("Automatic check-in is off. Enable it in Gym setup or check in now.", systemImage: "location.slash")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else if app.authState != .authorizedAlways && app.authState != .whileUsing {
                        Label("Allow location access in Settings to use automatic check-in.", systemImage: "location.slash")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        Label("Waiting to detect you inside the gym area", systemImage: "location")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Text("A \(app.autoCheckInDelayMinutes)-minute countdown starts after your iPhone confirms you are inside. With While Using permission, keep the app open for arrival detection. If you are already at the gym, check its saved map pin and boundary in Gym setup.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Text(app.authState == .authorizedAlways
                     ? "Auto check-out after \(app.autoCheckOutDelayMinutes) min outside with driving detected."
                     : "Manual mode: tap Check out when you leave.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .background {
            if showsCheckInButton && isVisible && !showingCards && !app.showBarcode
                && app.pendingReveal == nil && scenePhase == .active {
                ShakeCheckInView(onShake: handleShake)
                    .frame(width: 1, height: 1)
            }
        }
        .onAppear { isVisible = true }
        .onChange(of: brightnessBoost) { _, on in setBoost(on) }
        .onDisappear {
            isVisible = false
            if brightnessBoost { brightnessBoost = false; setBoost(false) }
        }
        .sheet(isPresented: $showingCards) {
            NavigationStack {
                MembershipCardsScreen()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { showingCards = false }
                        }
                    }
            }
        }
    }

    @ViewBuilder
    private var barcodeCard: some View {
        if let card = app.displayedMembershipCard {
            VStack(spacing: 8) {
                if let image = displayImage(for: card) {
                    Image(uiImage: image)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .padding(12)
                        .background(Color.white, in: RoundedRectangle(cornerRadius: 12))
                        .scaleEffect(zoom * pinch)
                        .rotationEffect(.degrees(rotation))
                        .gesture(
                            MagnifyGesture()
                                .updating($pinch) { value, state, _ in state = value.magnification }
                                .onEnded { value in zoom = min(max(zoom * value.magnification, 1), 4) }
                        )
                        .accessibilityLabel("Membership card")
                } else {
                    Label("Card image unavailable", systemImage: "photo.badge.exclamationmark")
                        .foregroundStyle(.secondary)
                }

                Text(card.label)
                    .font(.subheadline)
                if let membershipID = card.membershipID {
                    Text(membershipID)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
                Button("Choose or manage cards") { showingCards = true }
                    .font(.footnote)
            }
        } else {
            ContentUnavailableView {
                Label("No membership card", systemImage: "creditcard")
            } description: {
                Text("Scan a card, choose an image, or enter your membership ID.")
            } actions: {
                Button("Add a card") { showingCards = true }
                    .buttonStyle(.borderedProminent)
            }
        }
    }

    private func handleShake() {
        let appIsActive = scenePhase == .active
        let homeIsVisible = isVisible && !showingCards && !app.showBarcode
            && app.pendingReveal == nil
        let hasGym = app.gym != nil
        ShakeCheckInLog.logger.info("shake_received")
        guard ShakeCheckInGate.canCheckIn(appIsActive: appIsActive,
                                          homeIsVisible: homeIsVisible,
                                          visitState: app.visitState, hasGym: hasGym) else {
            ShakeCheckInLog.logger.info("shake_ignored active=\(appIsActive) visible=\(homeIsVisible) checked_out=\(app.visitState == .checkedOut) gym_present=\(hasGym)")
            return
        }
        ShakeCheckInLog.logger.info("shake_accepted")
        app.checkIn(source: "shake")
    }

    private func displayImage(for card: MembershipCard) -> UIImage? {
        if let data = card.imageData, let image = UIImage(data: data) {
            return image
        }
        guard card.barcodeSymbology == nil || card.barcodeSymbology == "code128",
              let membershipID = card.membershipID else { return nil }
        return BarcodeRenderer.code128(membershipID)
    }

    private func setBoost(_ on: Bool) {
        guard let screen = Self.currentScreen else { return }
        if on {
            savedBrightness = screen.brightness
            screen.brightness = 1.0
        } else if let saved = savedBrightness {
            screen.brightness = saved
            savedBrightness = nil
        }
    }

    private static var currentScreen: UIScreen? {
        UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.screen }
            .first
    }
}

enum BarcodeRenderer {
    private static let context = CIContext()

    /// Code 128 image for an ASCII membership number; nil if empty/unencodable.
    static func code128(_ value: String) -> UIImage? {
        guard !value.isEmpty, let data = value.data(using: .ascii) else { return nil }
        let filter = CIFilter.code128BarcodeGenerator()
        filter.message = data
        filter.quietSpace = 10
        guard let output = filter.outputImage?
            .transformed(by: CGAffineTransform(scaleX: 4, y: 4)),
              let cg = context.createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}

// MARK: - Checked in: ticker + check-out

@MainActor
private struct CheckedInPanel: View {
    @Environment(AppState.self) private var app
    let checkIn: Date

    var body: some View {
        VStack(spacing: 24) {
            Text("Checked in at \(checkIn.formatted(date: .omitted, time: .shortened))")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            TimelineView(.periodic(from: .now, by: 1)) { context in
                let elapsed = DurationMath.elapsed(since: checkIn, now: context.date)
                VStack(spacing: 8) {
                    Text(DurationMath.tickerString(elapsed))
                        .font(.system(size: 56, weight: .semibold, design: .rounded).monospacedDigit())
                        .contentTransition(.numericText())
                        .accessibilityLabel("Elapsed \(DurationMath.shortString(elapsed))")
                    if StaleSession.isStale(checkIn: checkIn, now: context.date) {
                        Label("Still inside after 3 hours?", systemImage: "clock.badge.questionmark")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                }
            }

            CurrentActivityCard()

            if let visit = app.openVisit {
                NavigationLink {
                    NoteEditorSheet(title: "Visit note", initialText: visit.note ?? "") { text in
                        try app.saveVisitNote(id: visit.id, text: text)
                    }
                } label: {
                    Label(visit.note == nil ? "Add visit note" : "Edit visit note", systemImage: "note.text")
                }
            }

            if let deadline = app.autoCheckOutDeadline {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    VStack(spacing: 4) {
                        Label(BoundaryCountdown.remainingSeconds(until: deadline, at: context.date) > 0
                              ? "Auto check-out in \(BoundaryCountdown.label(until: deadline, at: context.date))"
                              : "Waiting for driving evidence outside the gym", systemImage: "timer")
                            .monospacedDigit()
                        Text("Tap Check out now, or stay outside until the countdown ends and driving is detected. iOS may deliver updates late.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .font(.footnote)
                }
            }

            LearnModeCard()

            Button {
                app.showBarcode = true
            } label: {
                Label("Show membership barcode", systemImage: "barcode")
            }
            .buttonStyle(.bordered)

            Button(role: .destructive) {
                app.checkOut(source: "manual")
            } label: {
                Text("Check out")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 50)
            }
            .buttonStyle(.borderedProminent)

            Text(app.authState == .authorizedAlways
                 ? "Or leave and drive — check-out follows \(app.autoCheckOutDelayMinutes) minutes outside when driving is detected. iOS may deliver updates later."
                 : "Manual mode: tap when you leave.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

@MainActor
struct NoteEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let onSave: (String) throws -> Void
    @State private var text: String
    @State private var saveError: String?

    init(title: String, initialText: String, onSave: @escaping (String) throws -> Void) {
        self.title = title
        self.onSave = onSave
        _text = State(initialValue: initialText)
    }

    var body: some View {
        Form {
            Section("Notes") {
                TextEditor(text: $text)
                    .frame(minHeight: 180)
                    .accessibilityLabel(title)
            }
            Section {
                Button("Save note") {
                    do {
                        try onSave(text)
                        dismiss()
                    } catch {
                        saveError = "The note could not be saved. Please try again."
                    }
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .navigationTitle(title)
        .alert("Note not saved", isPresented: Binding(
            get: { saveError != nil }, set: { if !$0 { saveError = nil } })) {
                Button("OK", role: .cancel) { saveError = nil }
            } message: {
                Text(saveError ?? "Please try again.")
            }
    }
}
