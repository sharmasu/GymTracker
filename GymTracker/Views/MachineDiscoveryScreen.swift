import SwiftUI
import OSLog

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
    @State private var savedCaptureIDs: [UUID] = []
    @State private var captureLoadError: String?

    private let store = MachineAssociationStore(url: MachineAssociationStore.defaultURL)

    var body: some View {
        Form {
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
                                    scanner.capture(machine.id)
                                }
                                    .disabled(scanner.verifyingID != nil || scanner.capturingID != nil)
                            }
                            if scanner.liveFeed.machineID == machine.id {
                                FTMSLiveCommunicationView(records: scanner.liveFeed.records)
                            }
                            NavigationLink("View saved FTMS log") {
                                FTMSCaptureHistoryScreen(machineID: machine.id, machineName: machine.name)
                            }
                            .disabled(scanner.capturingID != nil)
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
                } else if savedCaptureIDs.isEmpty {
                    Text("No FTMS capture saved yet.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(savedCaptureIDs, id: \.self) { id in
                        NavigationLink(machineName(for: id)) {
                            FTMSCaptureHistoryScreen(machineID: id, machineName: machineName(for: id))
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
        }
        .onDisappear { scanner.stop() }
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
        scanner.machines.first(where: { $0.id == id })?.name ?? "Machine \(id.uuidString.prefix(8))"
    }

    private func loadCaptures() {
        do {
            let records = try FTMSCaptureStore(url: FTMSCaptureStore.defaultURL).loadAll()
            savedCaptureIDs = Array(Set(records.map(\.machineID))).sorted { $0.uuidString < $1.uuidString }
            captureLoadError = nil
        } catch {
            captureLoadError = "Saved FTMS captures could not be read. Existing data was not changed."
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
            Text("Updates appear as Bluetooth events are saved. Showing the latest 100 here; the full log is in Saved FTMS captures.")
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

private struct FTMSCaptureHistoryScreen: View {
    let machineID: UUID
    let machineName: String
    @State private var records: [FTMSCaptureRecord] = []
    @State private var loadError: String?

    var body: some View {
        List {
            Section {
                Text("Records are saved locally as they arrive. Hex values preserve the bytes the machine sent; the characteristic ID identifies their meaning. Some machines send updates only while a workout is running.")
                    .font(.footnote)
            }
            if let loadError {
                Text(loadError).foregroundStyle(.red)
            } else if records.isEmpty {
                Text("No captured FTMS records yet.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(records) { record in
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(record.event) · \(record.characteristicName)\(record.characteristic.map { " (\($0))" } ?? "")")
                            .font(.headline)
                        Text(record.time.formatted(date: .abbreviated, time: .standard))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if let detail = record.detail { Text(detail).textSelection(.enabled) }
                        if let value = record.valueHex {
                            Text(value).font(.caption.monospaced()).textSelection(.enabled)
                        }
                    }
                    .padding(.vertical, 3)
                }
            }
        }
        .navigationTitle(machineName)
        .onAppear {
            do {
                records = try FTMSCaptureStore(url: FTMSCaptureStore.defaultURL).load(machineID: machineID)
            } catch {
                loadError = "Saved records could not be read. The log was not changed."
            }
        }
    }
}
