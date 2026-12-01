import SwiftUI
import OSLog

private enum WorkoutDraftLog {
    static let logger = Logger(subsystem: "GymTracker", category: "WorkoutDrafts")
}

@MainActor
struct WorkoutDraftsScreen: View {
    @State private var drafts: [WorkoutDraft] = []
    @State private var editingDraft: WorkoutDraft?
    @State private var errorMessage: String?
    private let store = WorkoutDraftStore(url: WorkoutDraftStore.defaultURL)

    var body: some View {
        List {
            if drafts.isEmpty {
                ContentUnavailableView("No workout drafts yet",
                                       systemImage: "text.alignleft",
                                       description: Text("Describe a workout in plain English, then review the extracted details."))
            } else {
                ForEach(drafts) { draft in
                    Button {
                        editingDraft = draft
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(draft.name).font(.headline)
                            Text(draft.durationMinutes.map { "\($0) minutes" } ?? "Duration not set")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .navigationTitle("Workout drafts")
        .toolbar {
            Button {
                editingDraft = WorkoutDraftParser.parse(name: "", description: "")
            } label: {
                Label("New workout", systemImage: "plus")
            }
        }
        .sheet(item: $editingDraft) { draft in
            NavigationStack {
                WorkoutDraftEditor(draft: draft, onSave: save)
            }
        }
        .alert("Could not load workout drafts", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } })) {
                Button("OK", role: .cancel) { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "Please try again.")
            }
        .onAppear(perform: load)
    }

    private func load() {
        do {
            drafts = try store.load()
            WorkoutDraftLog.logger.info("drafts_loaded count=\(drafts.count)")
        } catch {
            errorMessage = "Your saved workout drafts could not be read. No data was changed."
            WorkoutDraftLog.logger.error("drafts_load_failed")
        }
    }

    private func save(_ draft: WorkoutDraft) throws {
        var updated = drafts
        if let index = updated.firstIndex(where: { $0.id == draft.id }) {
            updated[index] = draft
        } else {
            updated.append(draft)
        }
        do {
            try store.save(updated)
            drafts = updated
            WorkoutDraftLog.logger.info("draft_saved duration_present=\(draft.durationMinutes != nil) max_incline_present=\(draft.maximumIncline != nil)")
        } catch {
            WorkoutDraftLog.logger.error("draft_save_failed")
            throw error
        }
    }
}

@MainActor
private struct WorkoutDraftEditor: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss

    @State private var draft: WorkoutDraft
    @State private var errorMessage: String?
    let onSave: (WorkoutDraft) throws -> Void

    init(draft: WorkoutDraft, onSave: @escaping (WorkoutDraft) throws -> Void) {
        _draft = State(initialValue: draft)
        self.onSave = onSave
    }

    var body: some View {
        Form {
            Section("Describe your workout") {
                TextField("Workout name", text: $draft.name)
                TextEditor(text: $draft.originalDescription)
                    .frame(minHeight: 130)
                    .accessibilityLabel("Workout description")
                Button("Extract details from description") { extract() }
                    .disabled(draft.originalDescription.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            Section("Review the extracted details") {
                Picker("Setting", selection: $draft.setting) {
                    Text("Treadmill").tag(WorkoutDraft.Setting.treadmill)
                    Text("Track").tag(WorkoutDraft.Setting.track)
                    Text("Weight area").tag(WorkoutDraft.Setting.weightArea)
                    Text("Other").tag(WorkoutDraft.Setting.other)
                }
                Picker("Equipment", selection: $draft.equipment) {
                    Text("None").tag(WorkoutDraft.Equipment.none)
                    Text("Kettlebells").tag(WorkoutDraft.Equipment.kettlebells)
                    Text("With or without kettlebells").tag(WorkoutDraft.Equipment.optionalKettlebells)
                }
                numericField("Total minutes", \.durationMinutes)
                numericField("Change every (minutes)", \.intervalMinutes)
                numericField("Increase incline by", \.inclineUpPoints)
                numericField("Decrease incline by", \.inclineDownPoints)
                numericField("Maximum incline", \.maximumIncline)
                TextField("Weight amount", text: weightAmountBinding)
                    .keyboardType(.decimalPad)
                Picker("Weight unit", selection: $draft.weightUnit) {
                    Text("Not specified").tag(String?.none)
                    Text("Pounds").tag(Optional("lb"))
                    Text("Kilograms").tag(Optional("kg"))
                }
                if draft.setting == .treadmill && draft.inclineUpPoints != nil
                    && draft.maximumIncline == nil {
                    Text("Enter the treadmill's maximum incline before building a complete stage schedule.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if let gym = app.gym {
                    Picker("Gym position", selection: $draft.positionID) {
                        Text("None").tag(UUID?.none)
                        ForEach(app.positions.filter { $0.gymId == gym.id && !$0.isRetired }) { position in
                            Text(position.name).tag(Optional(position.id))
                        }
                    }
                }
            }
        }
        .navigationTitle("Workout draft")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { save() }
                    .disabled(draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .alert("Could not save workout", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } })) {
                Button("OK", role: .cancel) { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "Please try again.")
            }
    }

    private func numericField(_ label: String, _ keyPath: WritableKeyPath<WorkoutDraft, Int?>) -> some View {
        TextField(label, text: Binding(
            get: { draft[keyPath: keyPath].map { String($0) } ?? "" },
            set: { draft[keyPath: keyPath] = Int($0) }))
            .keyboardType(.numberPad)
    }

    private var weightAmountBinding: Binding<String> {
        Binding(get: { draft.weightAmount.map { String($0) } ?? "" },
                set: { draft.weightAmount = Double($0) })
    }

    private func extract() {
        var parsed = WorkoutDraftParser.parse(name: draft.name, description: draft.originalDescription)
        parsed.id = draft.id
        parsed.positionID = draft.positionID
        draft = parsed
        WorkoutDraftLog.logger.info("draft_extracted duration_present=\(parsed.durationMinutes != nil) interval_present=\(parsed.intervalMinutes != nil) max_incline_present=\(parsed.maximumIncline != nil)")
    }

    private func save() {
        do {
            try onSave(draft)
            dismiss()
        } catch {
            errorMessage = "Your workout draft could not be saved. Please try again."
        }
    }
}
