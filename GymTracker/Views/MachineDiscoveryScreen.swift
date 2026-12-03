import SwiftUI
import SwiftData
import OSLog
import UniformTypeIdentifiers

private enum MachineLinkLog {
    static let logger = Logger(subsystem: "GymTracker", category: "MachineLink")
}

@MainActor
struct MachineDiscoveryScreen: View {
    @Environment(AppState.self) private var app
    @State private var scanner = FTMSScanner()
    @State private var nfc = MachineNFCReader()
    @State private var associations: [MachineAssociation] = []
    @State private var selectedIdentity: MachineIdentity?
    @State private var selectedPositionID: UUID?
    @State private var errorMessage: String?
    @State private var savedMessage: String?
    @State private var isSavingLink = false
    @State private var savedCaptureSummaries: [FTMSInteractionSummary] = []
    @State private var captureLoadError: String?
    @State private var selectedCaptureHistory: FTMSHistorySelection?
    @State private var selectedLiveCapture: FTMSHistorySelection?

    private let store = MachineAssociationStore(url: MachineAssociationStore.defaultURL)

    var body: some View {
        Form {
            Section("FTMS capture status") {
                FTMSUnitPicker()
                Text(scanner.status)
                    .font(.footnote)
                if let machineID = scanner.liveFeed.machineID {
                    FTMSTreadmillSummaryView(records: scanner.liveFeed.records,
                                             isLive: scanner.capturingID == machineID)
                    Button("Open live FTMS screen") {
                        selectedLiveCapture = FTMSHistorySelection(
                            id: machineID, name: machineName(for: machineID))
                    }
                    Button("Open full machine log") {
                        selectedCaptureHistory = FTMSHistorySelection(
                            id: machineID, name: machineName(for: machineID))
                    }
                }
            }

            Section("Nearby FTMS machines") {
                Text("Turn on a machine, then scan. A machine appears only if it advertises the FTMS Bluetooth service. Signal strength does not reveal its location on the map.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                HStack {
                    Button(scanner.isScanning ? "Scan again" : "Scan for machines") { scanner.start() }
                        .disabled(scanner.verifyingID != nil || scanner.capturingID != nil)
                    if scanner.isScanning {
                        Button("Stop scan") { scanner.stop() }
                            .disabled(scanner.capturingID != nil)
                    }
                }
                Text(scanner.status)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if scanner.machines.isEmpty {
                    Text("No FTMS machines found yet. Some equipment advertises only after it is started or paired.")
                        .foregroundStyle(.secondary)
                }
                ForEach(scanner.machines) { machine in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(machine.name)
                            .font(.headline)
                        Text("Signal: \(machine.rssi) dBm · \(machine.isVerified ? machine.kind.displayName : "FTMS advertised")")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if machine.isVerified {
                            Label("FTMS verified", systemImage: "checkmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.green)
                            if let details = machine.inspection {
                                LabeledContent("Advertised name", value: machine.name)
                                LabeledContent("Manufacturer", value: details.manufacturer ?? "Not reported")
                                LabeledContent("Model", value: details.model ?? "Not reported")
                                LabeledContent("Data stream", value: details.dataCharacteristics.isEmpty
                                               ? "Not reported" : details.dataCharacteristics.joined(separator: ", "))
                                LabeledContent("Measurements", value: details.features.map {
                                    $0.measurements.isEmpty ? "None reported" : $0.measurements.joined(separator: ", ")
                                } ?? "Feature flags unavailable")
                                LabeledContent("Training status", value: details.hasTrainingStatus ? "Available" : "Not reported")
                                LabeledContent("Machine status", value: details.hasMachineStatus ? "Available" : "Not reported")
                                LabeledContent("Speed range", value: details.hasSpeedRange ? "Characteristic present" : "Not reported")
                                LabeledContent("Incline range", value: details.hasInclinationRange ? "Characteristic present" : "Not reported")
                                LabeledContent("Control point", value: details.hasControlPoint ? "Advertised; not used" : "Not reported")
                                Text("These are advertised capabilities, not live workout readings. A machine may omit manufacturer or model. The Bluetooth link uses an identifier assigned by this iPhone, not a machine serial number.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Button("Inspect again") { scanner.verify(machine.id) }
                                .disabled(scanner.verifyingID != nil)
                            if scanner.verifyingID == machine.id {
                                ProgressView("Reading machine…")
                                    .font(.caption)
                            }
                            if scanner.capturingID == machine.id {
                                Button("Stop FTMS capture") { scanner.stopCapture() }
                                Text("\(scanner.captureCount) records saved. Live values remain on this iPhone.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            } else {
                                Button("Capture live FTMS data") {
                                    app.recordFTMSCaptureTap(machineID: machine.id)
                                    MachineLinkLog.logger.info("ftms_capture_button_tapped")
                                    let event = scanner.capture(machine.id)
                                    app.recordFTMSCaptureImmediateResult(
                                        machineID: machine.id, event: event,
                                        errorDomain: scanner.captureSaveErrorDomain,
                                        errorCode: scanner.captureSaveErrorCode)
                                    MachineLinkLog.logger.info("ftms_capture_immediate_result event=\(event, privacy: .public) code=\(scanner.captureSaveErrorCode ?? 0)")
                                    loadCaptures()
                                    selectedLiveCapture = FTMSHistorySelection(id: machine.id, name: machine.name)
                                }
                                    .disabled(scanner.verifyingID != nil && scanner.verifyingID != machine.id
                                              || scanner.capturingID != nil)
                            }
                            if scanner.liveFeed.machineID == machine.id {
                                Button("Open live capture screen") {
                                    selectedLiveCapture = FTMSHistorySelection(id: machine.id,
                                                                               name: machine.name)
                                }
                                Text(scanner.status)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                FTMSLiveCommunicationView(records: scanner.liveFeed.records)
                            }
                            Button("View FTMS log") {
                                selectedCaptureHistory = FTMSHistorySelection(id: machine.id, name: machine.name)
                            }
                            Button("Link to a position") {
                                selectedIdentity = .ftms(machine.id)
                                selectedPositionID = linkedPositions(for: .ftms(machine.id)).first?.id
                                savedMessage = nil
                                MachineLinkLog.logger.info("ftms_link_selected")
                            }
                        } else {
                            HStack {
                                Button(machine.verificationFailed ? "Retry inspection" : "Inspect machine") {
                                    scanner.verify(machine.id)
                                }
                                .disabled(scanner.verifyingID != nil)
                                if scanner.verifyingID == machine.id {
                                    ProgressView("Reading machine…")
                                        .font(.caption)
                                }
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }

            Section("Saved FTMS captures") {
                Button("Refresh saved captures") { loadCaptures() }
                if let captureLoadError {
                    Text(captureLoadError).foregroundStyle(.red)
                } else if savedCaptureSummaries.isEmpty {
                    Text("No FTMS capture saved yet.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(savedCaptureSummaries) { summary in
                        Button(summary.displayName) {
                            selectedCaptureHistory = FTMSHistorySelection(id: summary.id,
                                                                         name: summary.displayName)
                        }
                    }
                }
            }

            Section("Tap machine NFC tag") {
                Text("NFC works by tapping one tag at close range; it cannot list nearby machines. The tag must contain readable NDEF text or a URL.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button("Read NFC tag") { nfc.scan() }
                    .disabled(!nfc.isAvailable)
                if !nfc.isAvailable {
                    Text("NFC reading needs a supported iPhone and an NFC-enabled signing team.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Text(nfc.status)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if let payload = nfc.payload {
                    LabeledContent("Tag content", value: payload)
                    Button("Link this tag to a position") {
                        selectedIdentity = .nfc(payload)
                        selectedPositionID = linkedPositions(for: .nfc(payload)).first?.id
                        MachineLinkLog.logger.info("nfc_link_selected")
                    }
                }
            }

            if let selectedIdentity {
                Section("Link machine to position") {
                    Text("A saved link identifies this machine in GymTracker. It does not keep Bluetooth connected or turn on a machine indicator.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    let matches = linkedPositions(for: selectedIdentity)
                    if !matches.isEmpty {
                        Text("Already linked to: \(matches.map(\.name).joined(separator: ", ")). Choose the correct position if this machine has moved.")
                            .font(.footnote)
                    }
                    Picker("Named position", selection: $selectedPositionID) {
                        Text("Choose a position").tag(UUID?.none)
                        ForEach(app.positions.filter { !$0.isRetired }) { position in
                            Text(position.name).tag(Optional(position.id))
                        }
                    }
                    if app.positions.allSatisfy(\.isRetired) {
                        NavigationLink("Add a named position") { PositionsScreen() }
                    }
                    Button { saveLink(selectedIdentity) } label: {
                        HStack {
                            Text("Save machine link")
                            if isSavingLink { ProgressView() }
                        }
                    }
                    .disabled(selectedPositionID == nil || isSavingLink)
                    if isSavingLink {
                        Text("Saving this machine to the selected position…")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    if let savedMessage {
                        Text(savedMessage)
                            .foregroundStyle(.green)
                    }
                }
            }

            if !associations.isEmpty {
                Section("Saved machine links") {
                    ForEach(associations) { link in
                        if let position = app.positions.first(where: { $0.id == link.positionID }) {
                            Button {
                                app.selectPosition(position.id)
                                MachineLinkLog.logger.info("linked_position_selected visit_open=\(app.openVisit != nil)")
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(position.name)
                                    Text(identityLabel(link.identity))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .disabled(app.openVisit == nil || position.isRetired)
                        }
                    }
                    Text("Selecting a linked position during a visit does not record an activity. Start it from Home when ready.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Gym machines")
        .onAppear {
            loadLinks()
            loadCaptures()
            scanner.start()
            MachineLinkLog.logger.info("ftms_capture_status_ready")
        }
        .onChange(of: FTMSTreadmillSummary(records: scanner.liveFeed.records).count) { _, count in
            if count == 1 {
                MachineLinkLog.logger.info("ftms_treadmill_first_reading_visible")
            }
        }
        .onDisappear {
            if selectedCaptureHistory == nil && selectedLiveCapture == nil { scanner.stop() }
        }
        .fullScreenCover(item: $selectedLiveCapture) { selection in
            LiveFTMSCaptureScreen(machineID: selection.id,
                                  machineName: selection.name,
                                  scanner: scanner) {
                selectedLiveCapture = nil
            }
        }
        .sheet(item: $selectedCaptureHistory) { selection in
            NavigationStack {
                FTMSCaptureHistoryScreen(machineID: selection.id,
                                         machineName: selection.name,
                                         scanner: scanner)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Done") { selectedCaptureHistory = nil }
                        }
                    }
            }
        }
        .alert("Machine link error", isPresented: Binding(
            get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("OK", role: .cancel) { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "Please try again.")
            }
    }

    private func linkedPositions(for identity: MachineIdentity) -> [Zone] {
        associations.filter { $0.identity == identity }
            .compactMap { link in app.positions.first { $0.id == link.positionID } }
    }

    private func machineName(for id: UUID) -> String {
        scanner.machines.first(where: { $0.id == id })?.name
            ?? savedCaptureSummaries.first(where: { $0.id == id })?.displayName
            ?? "Machine \(id.uuidString.prefix(8))"
    }

    private func loadCaptures() {
        do {
            let records = try FTMSCaptureStore(url: FTMSCaptureStore.defaultURL).loadAll()
            savedCaptureSummaries = FTMSCaptureReview.summaries(records)
            captureLoadError = nil
            MachineLinkLog.logger.info("ftms_saved_capture_names_ready count=\(self.savedCaptureSummaries.count)")
        } catch {
            captureLoadError = "Saved FTMS captures could not be read. Existing data was not changed."
            MachineLinkLog.logger.error("ftms_saved_capture_names_failed code=\((error as NSError).code)")
        }
    }

    private func identityLabel(_ identity: MachineIdentity) -> String {
        switch identity {
        case .ftms: return "FTMS Bluetooth machine"
        case .nfc: return "NFC tag"
        }
    }

    private func loadLinks() {
        do {
            associations = try store.load()
            MachineLinkLog.logger.info("links_loaded count=\(self.associations.count)")
        } catch {
            errorMessage = "Saved machine links could not be read. Existing data was not changed."
            MachineLinkLog.logger.error("links_load_failed")
        }
    }

    private func saveLink(_ identity: MachineIdentity) {
        guard let selectedPositionID, !isSavingLink else { return }
        savedMessage = nil
        if !associations.contains(where: { $0.identity == identity && $0.positionID == selectedPositionID }) {
            let updated = associations + [MachineAssociation(positionID: selectedPositionID,
                                                              identity: identity)]
            isSavingLink = true
            let store = store
            Task {
                do {
                    try await Task.detached(priority: .userInitiated) {
                        try store.save(updated)
                    }.value
                    associations = updated
                    savedMessage = "Machine linked to the selected position."
                    MachineLinkLog.logger.info("link_saved type=\(self.identityLabel(identity), privacy: .public)")
                } catch {
                    errorMessage = "Could not save this machine link. Please try again."
                    MachineLinkLog.logger.error("link_save_failed")
                }
                isSavingLink = false
            }
        } else {
            savedMessage = "Machine already linked to the selected position."
        }
    }
}

@MainActor
private struct FTMSLiveCommunicationView: View {
    let records: [FTMSCaptureRecord]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Live communication", systemImage: "waveform.path")
                .font(.subheadline.bold())
            FTMSTreadmillSummaryView(records: records, isLive: true)
            Text("Tracing starts when Capture is tapped. Showing the latest 100 events here; saved records remain in Saved FTMS captures. A save failure appears here even if the file cannot be written.")
                .font(.caption)
                .foregroundStyle(.secondary)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(records) { record in
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(record.time.formatted(date: .omitted, time: .standard)) · \(record.event) · \(record.characteristicName)")
                                    .font(.caption.monospaced().bold())
                                if let detail = record.detail {
                                    Text(detail).font(.caption.monospaced())
                                }
                                if let value = record.valueHex {
                                    Text("Bytes: \(value)").font(.caption.monospaced())
                                }
                            }
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(record.id)
                        }
                    }
                }
                .frame(height: 220)
                .onChange(of: records.last?.id) { _, id in
                    if let id { proxy.scrollTo(id, anchor: .bottom) }
                }
            }
        }
    }
}

private struct FTMSTreadmillSummaryView: View {
    let records: [FTMSCaptureRecord]
    let isLive: Bool
    @AppStorage("ftmsDisplayUnits") private var unitPreference = FTMSDisplayUnits.metric.rawValue

    private var summary: FTMSTreadmillSummary { FTMSTreadmillSummary(records: records) }
    private var units: FTMSDisplayUnits {
        FTMSDisplayUnits(rawValue: unitPreference) ?? .metric
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Treadmill readings: \(summary.count)\(isLive ? " · Live" : " · Saved")")
                .font(.subheadline.bold())
            if let speed = summary.latestSpeedKPH {
                Text("Latest belt speed: \(units.speed(fromKPH: speed).formatted(.number.precision(.fractionLength(2)))) \(units.speedSymbol)")
            }
            if let distance = summary.latestDistanceMeters {
                Text("Machine distance counter: \(units.distance(fromMeters: Double(distance)).formatted(.number.precision(.fractionLength(3)))) \(units.distanceSymbol)")
            }
            if summary.count == 0 {
                Text("Waiting for treadmill data (2ACD). Connection and inspection events may arrive first.")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.footnote)
        .accessibilityElement(children: .combine)
    }
}

private struct FTMSHistorySelection: Identifiable {
    let id: UUID
    let name: String
}

@MainActor
struct SavedFTMSInteractionsScreen: View {
    let scanner: FTMSScanner
    @Query(filter: #Predicate<AnalyticsEvent> {
        $0.eventName == "ftms_capture_tapped" || $0.eventName == "ftms_capture_immediate_result"
    }, sort: \AnalyticsEvent.timestamp, order: .reverse)
    private var analyticsEvents: [AnalyticsEvent]
    @State private var capturedRecords: [FTMSCaptureRecord] = []
    @State private var loadError: String?

    private var summaries: [FTMSInteractionSummary] {
        let interactions = analyticsEvents.compactMap { event -> FTMSInteractionEvent? in
            guard let id = event.payloadDictionary["machine_id"].flatMap(UUID.init(uuidString:)) else {
                return nil
            }
            return FTMSInteractionEvent(machineID: id, time: event.timestamp)
        }
        return FTMSCaptureReview.summaries(capturedRecords, interactionEvents: interactions)
    }

    var body: some View {
        List {
            if let loadError {
                ContentUnavailableView("Saved interactions unavailable",
                                       systemImage: "externaldrive.badge.exclamationmark",
                                       description: Text(loadError))
            } else if summaries.isEmpty {
                ContentUnavailableView("No machine interactions yet",
                                       systemImage: "waveform.path",
                                       description: Text("A machine appears here after you tap Capture live FTMS data. Saved logs remain available away from the gym."))
            } else {
                Section("Saved FTMS captures") {
                    ForEach(summaries) { summary in
                        NavigationLink {
                            FTMSCaptureHistoryScreen(machineID: summary.id,
                                                     machineName: summary.displayName,
                                                     scanner: scanner)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(summary.displayName).font(.headline)
                                Text("\(summary.recordCount == 0 ? "Analytics only" : "\(summary.recordCount) Bluetooth events") · Last interaction \(summary.lastEventAt.formatted(date: .abbreviated, time: .shortened))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Machine history")
        .onAppear(perform: load)
        .refreshable { load() }
    }

    private func load() {
        MachineLinkLog.logger.info("ftms_interactions_ready")
        do {
            let records = try FTMSCaptureStore(url: FTMSCaptureStore.defaultURL).loadAll()
            capturedRecords = records
            loadError = nil
            MachineLinkLog.logger.info("ftms_interactions_loaded machines=\(summaries.count) events=\(records.count)")
        } catch {
            loadError = "The saved log could not be read. Existing data was not changed."
            MachineLinkLog.logger.error("ftms_interactions_load_failed code=\((error as NSError).code)")
        }
    }
}

@MainActor
private struct FTMSCaptureHistoryScreen: View {
    let machineID: UUID
    let machineName: String
    let scanner: FTMSScanner

    @Query(filter: #Predicate<AnalyticsEvent> {
        $0.eventName == "ftms_capture_tapped" || $0.eventName == "ftms_capture_immediate_result"
    }, sort: \AnalyticsEvent.timestamp, order: .reverse)
    private var analyticsEvents: [AnalyticsEvent]
    @State private var records: [FTMSCaptureRecord] = []
    @State private var loadError: String?

    private var machineAnalytics: [AnalyticsEvent] {
        analyticsEvents.filter {
            $0.payloadDictionary["machine_id"].flatMap(UUID.init(uuidString:)) == machineID
        }
    }

    private var timeline: [FTMSInteractionLogEntry] {
        let appRecords = machineAnalytics.map {
            AnalyticsRecord(timestamp: $0.timestamp, eventName: $0.eventName,
                            payload: $0.payloadDictionary)
        }
        return FTMSInteractionLog.entries(machineID: machineID, analytics: appRecords,
                                          captures: records)
    }

    private var exportText: String {
        timeline.reversed().map { entry in
            let details = entry.details.keys.sorted().map { key in
                "\(key)=\(entry.details[key] ?? "")"
            }.joined(separator: "; ")
            return "\(entry.time.formatted(.iso8601)) | \(entry.source.rawValue) | \(entry.event) | \(details)"
        }.joined(separator: "\n")
    }

    var body: some View {
        List {
            Section("Current capture") {
                FTMSUnitPicker()
                Text(scanner.capturingID == machineID ? scanner.status : "Viewing saved events; no active connection to this machine.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                FTMSTreadmillSummaryView(records: records,
                                         isLive: scanner.capturingID == machineID)
                if scanner.capturingID == machineID {
                    ProgressView("Capture is active")
                }
                Text("FTMS analytics and communication events appear here as they arrive. Bluetooth bytes are saved locally when available.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section("Saved evidence") {
                if let loadError {
                    Text(loadError).foregroundStyle(.red)
                }
                if records.isEmpty && !machineAnalytics.isEmpty {
                    Text("This machine has \(machineAnalytics.count) saved app events but no saved Bluetooth communication events. Earlier Bluetooth events cannot be recovered; a new capture can record them.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else if !records.isEmpty {
                    Text(FTMSCaptureReview.outcome(records).explanation)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    Text("No saved events for this machine yet.")
                        .foregroundStyle(.secondary)
                }
                if !timeline.isEmpty {
                    ShareLink(item: FTMSLogTextFile(text: exportText),
                              preview: SharePreview("ftms_interaction.txt")) {
                        Label("Share machine events", systemImage: "square.and.arrow.up")
                    }
                }
            }

            Section("Event timeline (\(timeline.count))") {
                Text("App events show button taps and immediate results. Bluetooth events show actual connection and machine communication when a capture file was saved.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                ForEach(timeline) { entry in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(entry.event.replacingOccurrences(of: "_", with: " ").capitalized)
                            .font(.headline)
                        Text("\(entry.source == .app ? "App" : "Bluetooth") · \(entry.time.formatted(date: .abbreviated, time: .standard))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        ForEach(entry.details.keys.sorted(), id: \.self) { key in
                            Text("\(key): \(entry.details[key] ?? "")")
                                .font(.caption.monospaced())
                                .textSelection(.enabled)
                        }
                    }
                    .padding(.vertical, 3)
                }
            }
        }
        .navigationTitle(machineName)
        .onAppear {
            MachineLinkLog.logger.info("ftms_history_ready")
            do {
                records = try FTMSCaptureStore(url: FTMSCaptureStore.defaultURL).load(machineID: machineID)
                loadError = nil
                MachineLinkLog.logger.info("ftms_history_loaded count=\(records.count)")
            } catch {
                loadError = "Saved records could not be read. The log was not changed."
                MachineLinkLog.logger.error("ftms_history_load_failed code=\((error as NSError).code)")
            }
            appendLiveRecords()
            MachineLinkLog.logger.info("ftms_history_timeline_visible app=\(machineAnalytics.count) bluetooth=\(records.count)")
            MachineLinkLog.logger.info("ftms_history_treadmill_readings_visible count=\(FTMSTreadmillSummary(records: records).count)")
        }
        .onChange(of: scanner.captureCount) { _, _ in
            appendLiveRecords()
        }
        .onChange(of: scanner.liveFeed.records.last?.id) { _, _ in
            appendLiveRecords()
        }
        .onChange(of: machineAnalytics.count) { _, count in
            MachineLinkLog.logger.info("ftms_history_analytics_visible count=\(count)")
        }
    }

    private func appendLiveRecords() {
        guard scanner.liveFeed.machineID == machineID else { return }
        let existingIDs = Set(records.map(\.id))
        let newRecords = scanner.liveFeed.records.filter { !existingIDs.contains($0.id) }
        guard !newRecords.isEmpty else { return }
        records.append(contentsOf: newRecords)
        MachineLinkLog.logger.info("ftms_history_live_records_added count=\(newRecords.count) total=\(records.count)")
    }
}

private struct FTMSLogTextFile: Transferable {
    let text: String

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .plainText) { file in
            Data(file.text.utf8)
        }
        .suggestedFileName("ftms_interaction.txt")
    }
}
