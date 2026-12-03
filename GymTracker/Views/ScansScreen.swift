import SwiftUI
import OSLog

private enum ScansLog {
    static let logger = Logger(subsystem: "GymTracker", category: "MachineGrid")
}

@MainActor
struct ScansScreen: View {
    @State private var scanner = FTMSScanner()
    @State private var layout = MachineGridLayout()
    @State private var selection: MachineAssignmentSelection?
    @State private var message: String?
    @State private var errorMessage: String?

    private let store = MachineGridStore(url: MachineGridStore.defaultURL)

    private var unassignedMachines: [FTMSDiscovery] {
        scanner.machines.filter { layout.slot(for: $0.id) == nil }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Machine layout").font(.title2.bold())
                            Text("\(scanner.machines.count) FTMS signals found")
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Scan") {
                            ScansLog.logger.info("machine_grid_scan_requested")
                            scanner.start()
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(scanner.verifyingID != nil || scanner.capturingID != nil)
                    }

                    Text(scanner.status)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Text("Blocks are saved physical positions. A detected signal appears on a block only after you confirm the assignment.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)

                    NavigationLink {
                        SavedFTMSInteractionsScreen(scanner: scanner)
                    } label: {
                        Label("Past machine interactions", systemImage: "clock.arrow.circlepath")
                    }

                    NavigationLink {
                        MachineDiscoveryScreen()
                    } label: {
                        Label("Find and capture FTMS machines", systemImage: "waveform.path")
                    }

                    HStack {
                        Stepper("Rows: \(layout.rows)", value: Binding(
                            get: { layout.rows },
                            set: { resize(rows: $0, columns: layout.columns) }), in: 1...8)
                        Stepper("Columns: \(layout.columns)", value: Binding(
                            get: { layout.columns },
                            set: { resize(rows: layout.rows, columns: $0) }), in: 1...8)
                    }
                    .font(.footnote)

                    MachineGridView(layout: layout, machines: scanner.machines,
                                    liveFeed: scanner.liveFeed,
                                    capturingID: scanner.capturingID) { slot in
                        ScansLog.logger.info("machine_grid_block_selected assigned=\(layout.machineID(at: slot) != nil)")
                        selection = MachineAssignmentSelection(slot: slot,
                                                               machineID: layout.machineID(at: slot))
                    }

                    if let message {
                        Text(message).font(.footnote).foregroundStyle(.green)
                    }
                    if let errorMessage {
                        Text(errorMessage).font(.footnote).foregroundStyle(.red)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("Signals not assigned to a block (\(unassignedMachines.count))")
                            .font(.headline)
                        if unassignedMachines.isEmpty {
                            Text("Scan to find machines, then assign each signal to its physical block.")
                                .foregroundStyle(.secondary)
                        }
                        ForEach(unassignedMachines) { machine in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(machine.name)
                                    Text("FTMS signal · \(machine.rssi) dBm")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Identify") {
                                    ScansLog.logger.info("machine_grid_signal_selected")
                                    let slot = layout.slotNumbers.first { layout.machineID(at: $0) == nil } ?? 1
                                    selection = MachineAssignmentSelection(slot: slot, machineID: machine.id)
                                }
                                .buttonStyle(.bordered)
                            }
                            .padding(.vertical, 4)
                        }
                    }

                    HStack(spacing: 8) {
                        Label("Detected", systemImage: "dot.radiowaves.left.and.right")
                        Label("Not detected", systemImage: "circle.dashed")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)

                    Text("Not detected does not mean vacant. A machine may be off, out of range, or not advertising FTMS.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)

                }
                .padding()
            }
            .navigationTitle("Scans")
            .sheet(item: $selection) { selection in
                MachineAssignmentScreen(selection: selection, layout: layout,
                                        scanner: scanner,
                                        onSave: saveAssignment,
                                        onClear: clearAssignment)
            }
            .onAppear {
                ScansLog.logger.info("machine_grid_ready")
                do {
                    layout = try store.load()
                    errorMessage = nil
                    ScansLog.logger.info("machine_grid_loaded blocks=\(layout.slotNumbers.count) assigned=\(layout.assignments.count)")
                } catch {
                    errorMessage = "Saved machine layout could not be read. Existing data was not changed."
                    ScansLog.logger.error("machine_grid_load_failed code=\((error as NSError).code)")
                }
                scanner.start()
            }
            .onDisappear {
                if selection == nil { scanner.stop() }
            }
        }
    }

    private func resize(rows: Int, columns: Int) {
        guard !layout.assignments.keys.contains(where: { $0 > rows * columns }) else {
            errorMessage = "Remove assignments from the last blocks before shrinking the layout."
            ScansLog.logger.info("machine_grid_resize_rejected reason=assigned_block_would_be_hidden")
            return
        }
        var updated = layout
        updated.resize(rows: rows, columns: columns)
        _ = persist(updated, event: "machine_grid_resized")
    }

    private func saveAssignment(slot: Int, machineID: UUID, label: String) -> Bool {
        guard layout.slotNumbers.contains(slot),
              scanner.machines.contains(where: { $0.id == machineID }) else {
            errorMessage = "Scan again and choose a currently detected FTMS machine."
            ScansLog.logger.info("machine_grid_assignment_rejected reason=signal_not_detected")
            return false
        }
        let name = label.trimmingCharacters(in: .whitespacesAndNewlines)
        var updated = layout
        let savedName = name.isEmpty
            ? scanner.machines.first(where: { $0.id == machineID })?.name : name
        updated.assign(machineID, to: slot, name: savedName)
        ScansLog.logger.info("machine_grid_assignment_started block=\(slot)")
        return persist(updated, event: "machine_grid_assignment_saved")
    }

    private func clearAssignment(slot: Int) -> Bool {
        guard layout.machineID(at: slot) != nil else { return true }
        var updated = layout
        updated.removeAssignment(at: slot)
        ScansLog.logger.info("machine_grid_assignment_clear_started block=\(slot)")
        return persist(updated, event: "machine_grid_assignment_cleared")
    }

    private func persist(_ updated: MachineGridLayout, event: String) -> Bool {
        do {
            try store.save(updated)
            layout = updated
            message = "Machine layout saved on this iPhone."
            errorMessage = nil
            ScansLog.logger.info("\(event, privacy: .public) blocks=\(updated.slotNumbers.count) assigned=\(updated.assignments.count)")
            return true
        } catch {
            errorMessage = "Could not save the machine layout. Please try again."
            ScansLog.logger.error("machine_grid_save_failed code=\((error as NSError).code)")
            return false
        }
    }
}

private struct MachineAssignmentSelection: Identifiable {
    let slot: Int
    let machineID: UUID?
    var id: Int { slot }
}

private struct MachineGridView: View {
    let layout: MachineGridLayout
    let machines: [FTMSDiscovery]
    let liveFeed: FTMSLiveFeed
    let capturingID: UUID?
    let onSelect: (Int) -> Void

    var body: some View {
        Group {
            if layout.columns > 2 {
                ScrollView(.horizontal) {
                    grid(columns: Array(repeating: GridItem(.fixed(140), spacing: 12),
                                        count: layout.columns))
                }
            } else {
                grid(columns: Array(repeating: GridItem(.flexible(), spacing: 12),
                                    count: layout.columns))
            }
        }
    }

    private func grid(columns: [GridItem]) -> some View {
        LazyVGrid(columns: columns, spacing: 12) {
            ForEach(layout.slotNumbers, id: \.self) { slot in
                let machineID = layout.machineID(at: slot)
                let machine = machines.first { $0.id == machineID }
                let receivingData = capturingID == machineID && liveFeed.machineID == machineID
                    && liveFeed.records.contains {
                        $0.event == "value"
                        && ["2ACD", "2ACE", "2ACF", "2AD0", "2AD1", "2AD2"].contains($0.characteristic ?? "")
                    }
                MachineGridBlock(number: slot,
                                 name: layout.name(at: slot) ?? machine?.name,
                                 status: machineID == nil ? .unassigned
                                     : machine == nil ? .notDetected
                                     : receivingData ? .receivingData : .detected) {
                    onSelect(slot)
                }
            }
        }
    }
}

private enum MachineGridStatus {
    case unassigned
    case notDetected
    case detected
    case receivingData

    var title: String {
        switch self {
        case .unassigned: return "Unassigned"
        case .notDetected: return "Not detected"
        case .detected: return "Detected"
        case .receivingData: return "Receiving data"
        }
    }

    var symbol: String {
        switch self {
        case .unassigned: return "questionmark.circle"
        case .notDetected: return "circle.dashed"
        case .detected: return "dot.radiowaves.left.and.right"
        case .receivingData: return "waveform.path"
        }
    }
}

private struct MachineGridBlock: View {
    let number: Int
    let name: String?
    let status: MachineGridStatus
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 7) {
                Text("\(number)").font(.title2.bold())
                Text(name ?? "Machine \(number)")
                    .font(.subheadline)
                    .lineLimit(1)
                Label(status.title, systemImage: status.symbol)
                    .font(.caption)
                    .foregroundStyle(status == .receivingData ? .green : .secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 94, alignment: .leading)
            .padding(10)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Machine \(number), \(name ?? status.title), \(status.title)")
    }
}

@MainActor
private struct MachineAssignmentScreen: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    let selection: MachineAssignmentSelection
    let layout: MachineGridLayout
    let scanner: FTMSScanner
    let onSave: (Int, UUID, String) -> Bool
    let onClear: (Int) -> Bool

    @State private var selectedSlot: Int
    @State private var selectedMachineID: UUID?
    @State private var physicalLabel: String
    @State private var liveMachine: FTMSDiscovery?

    init(selection: MachineAssignmentSelection, layout: MachineGridLayout,
         scanner: FTMSScanner, onSave: @escaping (Int, UUID, String) -> Bool,
         onClear: @escaping (Int) -> Bool) {
        self.selection = selection
        self.layout = layout
        self.scanner = scanner
        self.onSave = onSave
        self.onClear = onClear
        _selectedSlot = State(initialValue: selection.slot)
        _selectedMachineID = State(initialValue: selection.machineID)
        _physicalLabel = State(initialValue: layout.name(at: selection.slot) ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Physical position") {
                    Picker("Block", selection: $selectedSlot) {
                        ForEach(layout.slotNumbers, id: \.self) { slot in
                            Text("Machine \(slot)").tag(slot)
                        }
                    }
                    TextField("Physical label (optional)", text: $physicalLabel)
                }
                Section("Nearby FTMS signals") {
                    if scanner.machines.isEmpty {
                        Text("No signals detected. Close this screen and scan again.")
                            .foregroundStyle(.secondary)
                    }
                    Picker("Signal", selection: $selectedMachineID) {
                        Text("Choose a signal").tag(UUID?.none)
                        if let selectedMachineID,
                           !scanner.machines.contains(where: { $0.id == selectedMachineID }) {
                            Text("Previously assigned device (not detected)")
                                .tag(Optional(selectedMachineID))
                        }
                        ForEach(scanner.machines) { machine in
                            Text(machine.name).tag(Optional(machine.id))
                        }
                    }
                    Text("Compare the broadcast name with the machine label, or start one machine and watch which signal produces live data. Signal strength alone does not confirm its position.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if let selectedMachineID,
                       scanner.machines.contains(where: { $0.id == selectedMachineID }) {
                        if scanner.capturingID == selectedMachineID {
                            Button("Stop live data check") { scanner.stopCapture() }
                        } else {
                            Button("Capture and view live FTMS data") {
                                ScansLog.logger.info("machine_grid_live_check_requested")
                                app.recordFTMSCaptureTap(machineID: selectedMachineID)
                                let event = scanner.capture(selectedMachineID)
                                app.recordFTMSCaptureImmediateResult(
                                    machineID: selectedMachineID, event: event,
                                    errorDomain: scanner.captureSaveErrorDomain,
                                    errorCode: scanner.captureSaveErrorCode)
                                liveMachine = scanner.machines.first { $0.id == selectedMachineID }
                                ScansLog.logger.info("machine_grid_live_screen_requested event=\(event, privacy: .public)")
                            }
                            .disabled(scanner.verifyingID != nil || scanner.capturingID != nil)
                        }
                        if scanner.liveFeed.machineID == selectedMachineID {
                            Button("Open live FTMS screen") {
                                liveMachine = scanner.machines.first { $0.id == selectedMachineID }
                                ScansLog.logger.info("machine_grid_live_screen_reopened")
                            }
                        }
                        Text(scanner.status)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        ForEach(Array(scanner.liveFeed.records.suffix(6))) { record in
                            Text("\(record.event) · \(record.characteristicName)")
                                .font(.caption.monospaced())
                        }
                    }
                }
                Section {
                    Button("Save assignment") {
                        guard let selectedMachineID else { return }
                        if onSave(selectedSlot, selectedMachineID, physicalLabel) { dismiss() }
                    }
                    .disabled(selectedMachineID == nil
                              || !scanner.machines.contains(where: { $0.id == selectedMachineID }))
                    if layout.machineID(at: selectedSlot) != nil {
                        Button("Remove assignment", role: .destructive) {
                            if onClear(selectedSlot) { dismiss() }
                        }
                    }
                } footer: {
                    Text("A saved Bluetooth match identifies the machine on this iPhone. If the machine resets its Bluetooth identity, assign it again. NFC matching needs an NFC-enabled build and a readable tag.")
                }
            }
            .navigationTitle("Identify machine")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
            .fullScreenCover(item: $liveMachine) { machine in
                LiveFTMSCaptureScreen(machineID: machine.id,
                                      machineName: machine.name,
                                      scanner: scanner) {
                    liveMachine = nil
                }
            }
        }
    }
}
