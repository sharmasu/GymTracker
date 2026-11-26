import SwiftUI
import SwiftData

@MainActor
struct VisitHistoryScreen: View {
    @Query(sort: \Visit.checkInTime, order: .reverse) private var visits: [Visit]

    var body: some View {
        List {
            ForEach(visits) { visit in
                NavigationLink {
                    VisitEditorView(visit: visit)
                } label: {
                    VisitHistoryRow(visit: visit)
                }
            }
        }
        .overlay {
            if visits.isEmpty {
                ContentUnavailableView("No visits yet",
                                       systemImage: "calendar.badge.clock",
                                       description: Text("Your visits will appear here."))
            }
        }
        .navigationTitle("Visit history")
    }
}

@MainActor
private struct VisitHistoryRow: View {
    let visit: Visit

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(visit.checkInTime, format: .dateTime.month().day().year())
                    .font(.headline)
                Text("Checked in at \(visit.checkInTime.formatted(date: .omitted, time: .shortened))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text(visit.duration.map(DurationMath.shortString) ?? "In progress")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }
}

@MainActor
private struct VisitEditorView: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss

    let visit: Visit
    @State private var checkInTime: Date
    @State private var checkOutTime: Date
    @State private var hasCheckOut: Bool
    @State private var showingSaveConfirmation = false
    @State private var showingDeleteConfirmation = false
    @State private var showingError = false
    @State private var errorMessage = ""

    init(visit: Visit) {
        self.visit = visit
        _checkInTime = State(initialValue: visit.checkInTime)
        _checkOutTime = State(initialValue: visit.checkOutTime ?? max(.now, visit.checkInTime.addingTimeInterval(60)))
        _hasCheckOut = State(initialValue: visit.checkOutTime != nil)
    }

    private var hasChanges: Bool {
        checkInTime != visit.checkInTime ||
        hasCheckOut != (visit.checkOutTime != nil) ||
        (hasCheckOut && checkOutTime != visit.checkOutTime)
    }

    var body: some View {
        Form {
            Section("Visit times") {
                DatePicker("Check-in", selection: $checkInTime,
                           displayedComponents: [.date, .hourAndMinute])
                if visit.checkOutTime == nil {
                    Toggle("Add check-out time", isOn: $hasCheckOut)
                }
                if hasCheckOut {
                    DatePicker("Check-out", selection: $checkOutTime,
                               displayedComponents: [.date, .hourAndMinute])
                } else {
                    LabeledContent("Check-out", value: "Still checked in")
                }
            }

            Section {
                Text("Changing these times updates duration, streaks, personal bests, and summaries. Activity event times stay as recorded.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button("Save changes") { confirmSave() }
                    .disabled(!hasChanges)
            }

            Section {
                Button("Delete visit", role: .destructive) {
                    showingDeleteConfirmation = true
                }
            }
        }
        .navigationTitle("Edit visit")
        .confirmationDialog("Save changed visit times?",
                            isPresented: $showingSaveConfirmation) {
            Button("Save changes") { saveChanges() }
        } message: {
            Text(confirmationSummary)
        }
        .confirmationDialog("Delete this visit?",
                            isPresented: $showingDeleteConfirmation) {
            Button("Delete visit", role: .destructive) { deleteVisit() }
        } message: {
            Text("Delete the visit from \(visit.checkInTime.formatted(date: .abbreviated, time: .shortened)) and its activity events? This changes streaks and statistics.")
        }
        .alert("Could not update visit", isPresented: $showingError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage)
        }
    }

    private var confirmationSummary: String {
        let oldCheckOut = visit.checkOutTime.map(format) ?? "Still open"
        let newCheckOut = hasCheckOut ? format(checkOutTime) : "Still open"
        return """
        Check-in: \(format(visit.checkInTime)) → \(format(checkInTime))
        Check-out: \(oldCheckOut) → \(newCheckOut))

        Duration, streaks, personal bests, and summaries will change. Activity event times will not change.
        """
    }

    private func format(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .shortened)
    }

    private func confirmSave() {
        if hasCheckOut && checkOutTime <= checkInTime {
            errorMessage = "Check-out must be after check-in."
            showingError = true
            return
        }
        showingSaveConfirmation = true
    }

    private func saveChanges() {
        do {
            try app.updateVisit(id: visit.id, checkIn: checkInTime,
                                checkOut: hasCheckOut ? checkOutTime : nil)
            dismiss()
        } catch {
            show(error)
        }
    }

    private func deleteVisit() {
        do {
            try app.deleteVisit(id: visit.id)
            dismiss()
        } catch {
            show(error)
        }
    }

    private func show(_ error: Error) {
        errorMessage = error is VisitCorrectionError
            ? error.localizedDescription
            : "Could not save this change. Please try again."
        showingError = true
    }
}
