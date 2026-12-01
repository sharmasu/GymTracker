import SwiftUI
import SwiftData

/// The checked-in control for choosing a position and recording timed activity.
@MainActor
struct CurrentActivityCard: View {
    @Environment(AppState.self) private var app
    @Query private var recordedActivities: [ZoneEvent]

    @State private var activityRaw = ActivityType.other.rawValue
    @State private var showingPositionPicker = false
    @State private var showingScanner = false
    @State private var showingCodeEntry = false
    @State private var showingNewPosition = false
    @State private var showingCodeChoices = false
    @State private var showingUnknownCode = false
    @State private var showingNoSuggestion = false
    @State private var codeInput = ""
    @State private var pendingCode = ""
    @State private var codeMatches: [Zone] = []
    @State private var scanError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Current activity", systemImage: "figure.strengthtraining.traditional")
                .font(.headline)

            if let active = app.activitySession.active {
                activeContent(active)
            } else if let paused = app.activitySession.paused {
                pausedContent(positionID: paused.positionID, activity: paused.activity)
            } else if let position = app.selectedPosition {
                selectedContent(position)
            } else {
                emptyContent
            }
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .onAppear(perform: setSuggestedActivity)
        .onChange(of: app.selectedPositionID) { _, _ in setSuggestedActivity() }
        .onChange(of: app.lastActivityGuess) { _, _ in
            if activityRaw == ActivityType.other.rawValue { setSuggestedActivity() }
        }
        .sheet(isPresented: $showingPositionPicker) {
            PositionPickerSheet { id in
                choosePosition(id)
                showingPositionPicker = false
            }
        }
        .sheet(isPresented: $showingScanner) {
            NavigationStack {
                MachineCodeScanner(onCode: { code in
                    showingScanner = false
                    processCode(code)
                }, onError: { message in
                    showingScanner = false
                    scanError = message
                })
                .navigationTitle("Scan machine code")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { showingScanner = false }
                    }
                }
            }
        }
        .sheet(isPresented: $showingCodeEntry) {
            NavigationStack {
                Form {
                    TextField("Machine code", text: $codeInput)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("Find position") {
                        showingCodeEntry = false
                        processCode(codeInput)
                    }
                    .disabled(PositionMatcher.normalizedCode(codeInput).isEmpty)
                }
                .navigationTitle("Enter machine code")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { showingCodeEntry = false }
                    }
                }
            }
        }
        .sheet(isPresented: $showingNewPosition) {
            NavigationStack {
                PositionEditor(initialCode: pendingCode)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Done") { showingNewPosition = false }
                        }
                    }
            }
        }
        .confirmationDialog("Which position has this code?", isPresented: $showingCodeChoices) {
            ForEach(codeMatches) { position in
                Button(position.name) { choosePosition(position.id) }
            }
        } message: {
            Text("This code is linked to more than one position.")
        }
        .alert("No position found", isPresented: $showingUnknownCode) {
            Button("Add position") { showingNewPosition = true }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Save this machine code with a named position, or choose a position manually.")
        }
        .alert("No suggestion yet", isPresented: $showingNoSuggestion) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Log this position on a few visits to build weekday suggestions.")
        }
        .alert("Scanner unavailable", isPresented: Binding(
            get: { scanError != nil },
            set: { if !$0 { scanError = nil } }
        )) {
            Button("Enter code") { showingCodeEntry = true }
            Button("Cancel", role: .cancel) { scanError = nil }
        } message: {
            Text(scanError ?? "")
        }
    }

    private func activeContent(_ active: ActivitySegmentSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(app.positions.first(where: { $0.id == active.positionID })?.name ?? "Position")
                .font(.subheadline)
            Text(active.activity.displayName)
                .font(.title3.weight(.semibold))
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Text(DurationMath.tickerString(DurationMath.elapsed(since: active.startTime, now: context.date)))
                    .monospacedDigit()
                    .accessibilityLabel("Activity elapsed \(DurationMath.shortString(DurationMath.elapsed(since: active.startTime, now: context.date)))")
            }
            HStack {
                Button("Pause") { app.pauseActivity() }
                Button("Finish") { app.finishActivity() }
                Button("Change position") { showingPositionPicker = true }
            }
            .buttonStyle(.bordered)
            NavigationLink {
                NoteEditorSheet(title: "Activity note",
                                initialText: recordedActivities.first(where: { $0.id == active.id })?.note ?? "") { text in
                    try app.saveActivityNote(id: active.id, text: text)
                }
            } label: {
                Label("Add or edit activity note", systemImage: "note.text")
            }
        }
    }

    private func pausedContent(positionID: UUID, activity: ActivityType) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("\(activity.displayName) paused")
                .font(.subheadline)
            Text(app.positions.first(where: { $0.id == positionID })?.name ?? "Position")
                .foregroundStyle(.secondary)
            HStack {
                Button("Resume") { app.resumeActivity() }
                    .buttonStyle(.borderedProminent)
                Button("Finish") { app.finishActivity() }
                    .buttonStyle(.bordered)
                Button("Change position") { showingPositionPicker = true }
                    .buttonStyle(.bordered)
            }
        }
    }

    private func selectedContent(_ position: Zone) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(position.name)
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button("Change") { showingPositionPicker = true }
                    .font(.footnote)
            }
            if let suggestion = app.activitySuggestion(for: position) {
                Text(suggestionText(suggestion, position: position))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else if let guess = app.lastActivityGuess, guess.activity != .other {
                Text("Phone motion suggests \(guess.activity.displayName). Please confirm.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Picker("Activity", selection: $activityRaw) {
                ForEach(ActivityType.allCases, id: \.self) { activity in
                    Text(activity.displayName).tag(activity.rawValue)
                }
            }
            Button("Start activity") {
                app.startActivity(ActivityType(raw: activityRaw))
            }
            .buttonStyle(.borderedProminent)
        }
    }

    private var emptyContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Choose where you are working out. Nothing is recorded until you start an activity.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Button {
                showingPositionPicker = true
            } label: {
                Label("Choose position", systemImage: "list.bullet")
            }
            .buttonStyle(.bordered)
            .tint(app.preferredPositionMethod == .manual ? Color.accentColor : Color.secondary)

            Button {
                if MachineCodeScanner.canScan {
                    showingScanner = true
                } else {
                    showingCodeEntry = true
                }
            } label: {
                Label("Scan machine code", systemImage: "barcode.viewfinder")
            }
            .buttonStyle(.bordered)
            .tint(app.preferredPositionMethod == .scan ? Color.accentColor : Color.secondary)

            Button {
                if let suggestion = app.suggestedPosition(at: app.now, obeyDelay: false) {
                    choosePosition(suggestion.positionID)
                    activityRaw = suggestion.activity.rawValue
                } else {
                    showingNoSuggestion = true
                }
            } label: {
                Label("Get suggestion", systemImage: "sparkles")
            }
            .buttonStyle(.bordered)

            if app.preferredPositionMethod == .suggest {
                TimelineView(.periodic(from: .now, by: 60)) { context in
                    if let suggestion = app.suggestedPosition(at: context.date),
                       let position = app.positions.first(where: { $0.id == suggestion.positionID }) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("You often use \(position.name) on this weekday.")
                                .font(.footnote)
                            Button("Choose \(position.name)") {
                                choosePosition(position.id)
                                activityRaw = suggestion.activity.rawValue
                            }
                        }
                    }
                }
            }
        }
    }

    private func suggestionText(_ suggestion: ActivitySuggestion, position: Zone) -> String {
        switch suggestion.reason {
        case .sameWeekday:
            return "Suggested \(suggestion.activity.displayName) from previous visits here on this weekday."
        case .otherDays:
            return "Suggested \(suggestion.activity.displayName) from past activity at \(position.name)."
        case .usualActivity:
            return "Usual activity: \(suggestion.activity.displayName)."
        }
    }

    private func setSuggestedActivity() {
        guard let position = app.selectedPosition else { return }
        activityRaw = app.activitySuggestion(for: position)?.activity.rawValue
            ?? app.lastActivityGuess?.activity.rawValue
            ?? ActivityType.other.rawValue
    }

    private func choosePosition(_ id: UUID) {
        if app.activitySession.active?.positionID != id,
           app.activitySession.active != nil,
           !app.finishActivity() {
            return
        }
        if app.activitySession.paused != nil { app.finishActivity() }
        app.selectPosition(id)
    }

    private func processCode(_ code: String) {
        pendingCode = PositionMatcher.normalizedCode(code)
        guard !pendingCode.isEmpty else { return }
        codeMatches = app.matchingPositions(for: pendingCode)
        switch codeMatches.count {
        case 0: showingUnknownCode = true
        case 1:
            if let position = codeMatches.first { choosePosition(position.id) }
        default: showingCodeChoices = true
        }
    }
}

@MainActor
private struct PositionPickerSheet: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    let onSelect: (UUID) -> Void

    private var recentIDs: [UUID] {
        var seen: Set<UUID> = []
        return app.positionHistory.sorted { $0.date > $1.date }
            .compactMap { log in
                guard seen.insert(log.positionID).inserted,
                      app.positions.contains(where: { $0.id == log.positionID && !$0.isRetired }) else {
                    return nil
                }
                return log.positionID
            }
            .prefix(3)
            .map { $0 }
    }

    var body: some View {
        NavigationStack {
            List {
                if !recentIDs.isEmpty {
                    Section("Recent") {
                        ForEach(recentIDs, id: \.self) { id in
                            if let position = app.positions.first(where: { $0.id == id }) {
                                Button(position.name) { onSelect(id) }
                            }
                        }
                    }
                }
                Section("All positions") {
                    ForEach(app.positions.filter { !$0.isRetired }) { position in
                        Button(position.name) { onSelect(position.id) }
                    }
                    if app.positions.allSatisfy(\.isRetired) {
                        Text("Add a position in the Gym tab to begin.")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("Choose position")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}
