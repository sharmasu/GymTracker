//
//  CheckOutRevealView.swift
//  GymTracker
//
//  FR-S2 variable-reward reveal shown after check-out. Items appear one by
//  one with staggered springs:
//    stage 1: session duration
//    stage 2: personal-best trophy (only when it IS a PB — variable reward)
//    stage 3: streak count (+ freeze note)
//    stage 4: insight line ("Your longest Tuesday ever.") + Done
//  Respects Reduce Motion (shows everything at once). Apple-only (SwiftUI).
//

import SwiftUI

@MainActor
struct CheckOutRevealView: View {
    let reveal: Reveal

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var stage = 0

    private let spring = Animation.spring(response: 0.5, dampingFraction: 0.62)

    var body: some View {
        VStack(spacing: 22) {
            if stage >= 1 {
                VStack(spacing: 4) {
                    Text("Session")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text(DurationMath.shortString(reveal.duration))
                        .font(.system(size: 52, weight: .bold, design: .rounded).monospacedDigit())
                }
                .transition(.scale(scale: 0.6).combined(with: .opacity))
            }

            if stage >= 2 && reveal.isPersonalBest {
                Label("Personal best!", systemImage: "trophy.fill")
                    .font(.title3.bold())
                    .foregroundStyle(.yellow)
                    .padding(.horizontal, 16).padding(.vertical, 8)
                    .background(.yellow.opacity(0.15), in: Capsule())
                    .transition(.scale(scale: 0.3).combined(with: .opacity))
            }

            if stage >= 3 {
                Label("\(reveal.streakCount)-day streak", systemImage: "flame.fill")
                    .font(.title3)
                    .foregroundStyle(.orange)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            if stage >= 4 {
                Text(reveal.insightLine)
                    .font(.headline)
                    .multilineTextAlignment(.center)
                    .transition(.opacity)
                Text("Visit #\(reveal.visitNumberThisMonth) this month")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .transition(.opacity)
                Button("Done") { dismiss() }
                    .buttonStyle(.borderedProminent)
                    .padding(.top, 8)
                    .transition(.opacity)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task { await runStages() }
        .sensoryFeedback(.success, trigger: stage == 2 && reveal.isPersonalBest)
    }

    private func runStages() async {
        if reduceMotion { stage = 4; return }
        // Delays (ms) before each stage; skip most of the trophy beat when there's no PB.
        let delays: [UInt64] = [150, reveal.isPersonalBest ? 650 : 120, 600, 650]
        for (index, delay) in delays.enumerated() {
            try? await Task.sleep(nanoseconds: delay * 1_000_000)
            withAnimation(spring) { stage = index + 1 }
        }
    }
}
