import SwiftUI
import SwiftData
import OSLog

@MainActor
struct LearnModeCard: View {
    @Environment(AppState.self) private var app
    @Environment(LearnModeRecorder.self) private var learnMode

    private var visitSessions: [LearnSession] {
        guard let visit = app.openVisit else { return [] }
        return learnMode.sessions(for: visit.id)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Learn Mode", systemImage: "waveform.path")
                .font(.headline)
            Text("Collect location and step evidence during this visit, including while your phone is locked. iOS decides when updates arrive; indoor GPS may be too imprecise to show a path.")
                .font(.footnote)
                .foregroundStyle(.secondary)

            if let active = learnMode.activeSession {
                Text("Collecting · \(active.samples.count) evidence updates")
                    .font(.subheadline)
                if let locationStatus = learnMode.locationStatus {
                    Text(locationStatus)
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
                Button("Stop Learn Mode") {
                    learnMode.stop(reason: "user_stopped")
                }
                .buttonStyle(.bordered)
            } else {
                Button("Start Learn Mode") {
                    guard let visit = app.openVisit else { return }
                    learnMode.start(visitID: visit.id, positionID: app.selectedPositionID)
                }
                .buttonStyle(.borderedProminent)
                .disabled(app.openVisit == nil || learnMode.storageError != nil)
            }

            if let latest = visitSessions.last {
                NavigationLink {
                    LearnReportView(session: latest)
                } label: {
                    Text("Review Learn Mode report")
                }
            }
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .alert("Learn Mode storage error", isPresented: Binding(
            get: { learnMode.storageError != nil },
            set: { if !$0 { learnMode.storageError = nil } })) {
                Button("OK", role: .cancel) { learnMode.storageError = nil }
            } message: {
                Text(learnMode.storageError ?? "Please try again.")
            }
    }
}

@MainActor
struct LearnReportView: View {
    @Environment(AppState.self) private var app
    @Query private var recordedEvents: [ZoneEvent]

    let session: LearnSession
    @State private var selectedPositionID: UUID?
    @State private var activityRaw = ActivityType.inclineWalk.rawValue
    @State private var errorMessage: String?
    @State private var saved = false

    init(session: LearnSession) {
        self.session = session
        _selectedPositionID = State(initialValue: session.positionID)
        let sessionID = session.id
        _recordedEvents = Query(filter: #Predicate<ZoneEvent> { $0.id == sessionID })
    }

    private var interpretation: LearningInterpretation {
        LearningAnalyzer.interpret(session)
    }

    private var stepCount: Int? {
        session.samples.compactMap(\.steps).max()
    }

    var body: some View {
        Form {
            Section("Collected evidence") {
                LabeledContent("Started", value: session.startedAt.formatted(date: .abbreviated, time: .shortened))
                LabeledContent("Evidence updates", value: "\(session.samples.count)")
                LabeledContent("Step count", value: stepCount.map(String.init) ?? "Unavailable")
                LabeledContent("Usable location fixes",
                               value: "\(LearningAnalyzer.usableLocationCount(session.samples)) of \(session.samples.count)")
                Text("Location and step updates arrive when iOS provides them, including in the background. Gaps may occur. Inaccurate indoor fixes are not treated as movement.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                NavigationLink("View evidence path") {
                    LearnEvidenceMap(session: session)
                }
                if session.wasInterrupted == true {
                    Text("This session was interrupted before it could be stopped normally.")
                        .foregroundStyle(.orange)
                }
            }

            Section("What the app can suggest") {
                switch interpretation {
                case .needsMoreData:
                    Text("Collect at least 15 minutes of evidence for a walking pattern.")
                case .walkingPattern:
                    Text("Sustained walking-like steps were detected. This cannot distinguish a treadmill from an indoor track.")
                case .inconclusive:
                    Text("The data does not support an activity guess yet.")
                }
                Text("Choose a gym position and activity to confirm what you actually did.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section("Confirm an activity") {
                if recordedEvents.isEmpty && !saved {
                    Picker("Position", selection: $selectedPositionID) {
                        Text("Choose a position").tag(UUID?.none)
                        ForEach(app.positions.filter { !$0.isRetired }) { position in
                            Text(position.name).tag(Optional(position.id))
                        }
                    }
                    Picker("Activity", selection: $activityRaw) {
                        ForEach(ActivityType.allCases, id: \.self) { activity in
                            Text(activity.displayName).tag(activity.rawValue)
                        }
                    }
                    Button("Record confirmed activity") { confirm() }
                        .disabled(session.endedAt == nil || selectedPositionID == nil)
                } else {
                    Label("Activity recorded for this period", systemImage: "checkmark.circle.fill")
                }
            }
        }
        .navigationTitle("Learn Mode report")
        .onAppear {
            LearnModeLog.logger.info("report_opened interpretation=\(self.interpretation.rawValue, privacy: .public) samples=\(self.session.samples.count)")
        }
        .alert("Could not record activity", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } })) {
                Button("OK", role: .cancel) { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "Please try again.")
            }
    }

    private func confirm() {
        guard let selectedPositionID else { return }
        do {
            try app.confirmLearnedSession(session, positionID: selectedPositionID,
                                          activity: ActivityType(raw: activityRaw))
            saved = true
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
