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
                Group {
                    if app.visitState == .checkedIn, let visit = app.openVisit {
                        CheckedInPanel(checkIn: visit.checkInTime)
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
    let showsCheckInButton: Bool

    @State private var zoom: CGFloat = 1
    @GestureState private var pinch: CGFloat = 1
    @State private var rotation: Double = 0
    @State private var brightnessBoost = false
    @State private var savedBrightness: CGFloat?
    @State private var showingCards = false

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
                    Text("Auto check-in at \(deadline.formatted(date: .omitted, time: .shortened))")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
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

                Text(app.authState == .authorizedAlways
                     ? "Auto check-out when you leave the gym zone."
                     : "Manual mode: tap Check out when you leave.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .onChange(of: brightnessBoost) { _, on in setBoost(on) }
        .onDisappear { if brightnessBoost { brightnessBoost = false; setBoost(false) } }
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

            ActivityChip()

            Button {
                app.showBarcode = true
            } label: {
                Label("Show membership barcode", systemImage: "barcode")
            }
            .buttonStyle(.bordered)

            Spacer()

            Button(role: .destructive) {
                app.checkOut(source: "manual")
            } label: {
                Text("Check out")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 50)
            }
            .buttonStyle(.borderedProminent)

            Text(app.authState == .authorizedAlways
                 ? "Or just leave — auto check-out may take 5–10 min."
                 : "Manual mode: tap when you leave.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

/// One-tap confirm/correct for a low-confidence CoreMotion guess.
@MainActor
private struct ActivityChip: View {
    @Environment(AppState.self) private var app

    var body: some View {
        if let guess = app.lastActivityGuess, guess.activity != .other || guess.confidence > 0 {
            HStack(spacing: 8) {
                Image(systemName: guess.needsConfirmation ? "questionmark.circle" : "checkmark.circle.fill")
                Text(guess.needsConfirmation ? "Looks like \(guess.activity.displayName)?" : guess.activity.displayName)
                if guess.needsConfirmation {
                    Button("Yes") { app.confirmActivity(guess.activity, source: .confirmed) }
                    Menu("Change") {
                        ForEach(ActivityType.allCases, id: \.self) { type in
                            Button(type.displayName) { app.confirmActivity(type, source: .confirmed) }
                        }
                    }
                }
            }
            .font(.footnote)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(.thinMaterial, in: Capsule())
        }
    }
}
