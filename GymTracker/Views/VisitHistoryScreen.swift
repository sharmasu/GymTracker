import SwiftUI
import SwiftData
import OSLog

private enum ActivityHistoryLog {
    static let logger = Logger(subsystem: "GymTracker", category: "ActivityHistory")
}

@MainActor
struct VisitHistoryScreen: View {
    @Query(sort: \Visit.checkInTime, order: .reverse) private var visits: [Visit]
    @State private var mergeDay: VisitHistoryDay?

    private var days: [VisitHistoryDay] {
        Dictionary(grouping: visits) { Calendar.current.startOfDay(for: $0.checkInTime) }
            .map { VisitHistoryDay(date: $0.key, visits: $0.value) }
            .sorted { $0.date > $1.date }
    }

    var body: some View {
        List {
            ForEach(days) { day in
                Section {
                    ForEach(day.visits) { visit in
                        NavigationLink {
                            VisitEditorView(visit: visit)
                        } label: {
                            VisitHistoryRow(visit: visit)
                        }
                    }
                } header: {
                    HStack {
                        Text(day.date, format: .dateTime.month().day().year())
                        Spacer()
                        if day.visits.count > 1 {
                            Button("Merge visits") { mergeDay = day }
                        }
                    }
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
        .sheet(item: $mergeDay) { day in
            VisitMergeSheet(visits: day.visits)
        }
    }
}

private struct VisitHistoryDay: Identifiable {
    let date: Date
    let visits: [Visit]
    var id: Date { date }
}

@MainActor
private struct VisitMergeSheet: View {
    @Environment(AppState.self) private var app
    @Environment(LearnModeRecorder.self) private var learnMode
    @Environment(\.dismiss) private var dismiss
    @Query private var activityEvents: [ZoneEvent]

    let visits: [Visit]
    @State private var selectedIDs: Set<UUID> = []
    @State private var showingConfirmation = false
    @State private var errorMessage: String?

    private var selected: [Visit] { visits.filter { selectedIDs.contains($0.id) } }
    private var plan: VisitMergePlan? {
        try? VisitMergePlan(selected.map(\.snapshot), calendar: .current)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(visits) { visit in
                        Button {
                            if selectedIDs.contains(visit.id) {
                                selectedIDs.remove(visit.id)
                            } else {
                                selectedIDs.insert(visit.id)
                            }
                        } label: {
                            HStack {
                                Image(systemName: selectedIDs.contains(visit.id)
                                      ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selectedIDs.contains(visit.id) ? .blue : .secondary)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("\(visit.checkInTime.formatted(date: .omitted, time: .shortened))–\(visit.checkOutTime?.formatted(date: .omitted, time: .shortened) ?? "In progress")")
                                    Text(visit.duration.map(DurationMath.shortString) ?? "In progress")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if visit.note != nil { Image(systemName: "note.text") }
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(selectedIDs.contains(visit.id) ? "Selected" : "Select") visit starting \(visit.checkInTime.formatted(date: .abbreviated, time: .shortened))")
                    }
                } header: {
                    Text("Choose two or more visits")
                } footer: {
                    Text("Select only entries from one gym stay. A merge includes the gaps between them.")
                }

                if let plan {
                    Section("Merge preview") {
                        LabeledContent("Combined visit") {
                            Text("\(plan.checkIn.formatted(date: .omitted, time: .shortened))–\(plan.checkOut.formatted(date: .omitted, time: .shortened))")
                        }
                        LabeledContent("Total span", value: DurationMath.shortString(plan.checkOut.timeIntervalSince(plan.checkIn)))
                        LabeledContent("Visit notes", value: "\(selected.filter { $0.note != nil }.count) retained")
                        LabeledContent("Recorded activities", value: "\(activityEvents.filter { selectedIDs.contains($0.visitId) }.count) retained")
                        LabeledContent("Learn Mode reports", value: "\(selected.reduce(0) { $0 + learnMode.sessions(for: $1.id).count }) retained")
                    }
                }
            }
            .navigationTitle("Merge visits")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Merge") { showingConfirmation = true }
                        .disabled(plan == nil)
                }
            }
            .confirmationDialog("Merge \(selected.count) visits?",
                                isPresented: $showingConfirmation) {
                Button("Merge selected visits", role: .destructive) { merge() }
            } message: {
                Text("One visit will span \(plan.map { DurationMath.shortString($0.checkOut.timeIntervalSince($0.checkIn)) } ?? "—"). Notes, activities, and Learn Mode reports will be kept. The other selected visit records will be removed.")
            }
            .alert("Could not merge visits", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "Please try again.")
            }
        }
    }

    private func merge() {
        do {
            try app.mergeVisits(ids: selectedIDs, learnMode: learnMode)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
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
                if let checkOutTime = visit.checkOutTime {
                    Text("Checked out at \(checkOutTime.formatted(date: .omitted, time: .shortened)) · \(checkOutReason)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Text(visit.duration.map(DurationMath.shortString) ?? "In progress")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    private var checkOutReason: String {
        switch visit.checkOutSource {
        case "auto_driving": "Outside + driving"
        case "auto_outside": "Outside timer"
        case "manual": "Manual"
        case .none: "Source unavailable"
        case .some(let source): source
        }
    }
}

@MainActor
private struct VisitEditorView: View {
    @Environment(AppState.self) private var app
    @Environment(LearnModeRecorder.self) private var learnMode
    @Environment(\.dismiss) private var dismiss
    @Query private var activityEvents: [ZoneEvent]
    @Query private var positions: [Zone]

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
        let visitID = visit.id
        _activityEvents = Query(filter: #Predicate<ZoneEvent> { $0.visitId == visitID },
                                sort: \ZoneEvent.startTime)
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
            if !learnMode.sessions(for: visit.id).isEmpty {
                Section("Learn Mode reports") {
                    ForEach(learnMode.sessions(for: visit.id)) { session in
                        NavigationLink {
                            LearnReportView(session: session)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(session.startedAt.formatted(date: .abbreviated, time: .shortened))
                                Text("\(session.samples.count) samples · \(LearningAnalyzer.interpret(session) == .walkingPattern ? "Walking pattern" : "Review evidence")")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }

            Section("Recorded activities") {
                if activityEvents.isEmpty {
                    Text("No activities recorded for this visit.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(activityEvents) { event in
                        NavigationLink {
                            NoteEditorSheet(title: "Activity note", initialText: event.note ?? "") { text in
                                try app.saveActivityNote(id: event.id, text: text)
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(event.activityType.displayName)
                                    .font(.headline)
                                Text(positions.first(where: { $0.id == event.zoneId })?.name ?? "Unknown position")
                                    .font(.subheadline)
                                Text(activityTimeDescription(event))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                if let note = event.note, !note.isEmpty {
                                    Text(note)
                                        .font(.caption)
                                        .lineLimit(2)
                                }
                            }
                        }
                    }
                }
            }

            Section("Visit note") {
                if let note = visit.note, !note.isEmpty {
                    Text(note)
                }
                NavigationLink(visit.note == nil ? "Add visit note" : "Edit visit note") {
                    NoteEditorSheet(title: "Visit note", initialText: visit.note ?? "") { text in
                        try app.saveVisitNote(id: visit.id, text: text)
                    }
                }
            }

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
        .onAppear {
            ActivityHistoryLog.logger.info("visit_activities_opened count=\(activityEvents.count)")
        }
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

    private func activityTimeDescription(_ event: ZoneEvent) -> String {
        let start = event.startTime.formatted(date: .omitted, time: .shortened)
        guard let end = event.endTime else { return "Started \(start) · In progress" }
        let duration = DurationMath.shortString(max(0, end.timeIntervalSince(event.startTime)))
        return "\(start)–\(end.formatted(date: .omitted, time: .shortened)) · \(duration)"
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
