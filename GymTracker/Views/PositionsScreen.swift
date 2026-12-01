import SwiftUI

@MainActor
struct PositionsScreen: View {
    @Environment(AppState.self) private var app

    var body: some View {
        @Bindable var app = app
        Form {
            Section {
                Picker("Preferred position method", selection: $app.preferredPositionMethod) {
                    ForEach(PositionSelectionMethod.allCases, id: \.self) { method in
                        Text(method.displayName).tag(method)
                    }
                }
                if app.preferredPositionMethod == .suggest {
                    Stepper("Suggest after \(app.positionSuggestionDelayMinutes) min",
                            value: $app.positionSuggestionDelayMinutes, in: 1...30)
                    Text("Suggestions use your weekday history while the app is open. They cannot detect an exact indoor machine.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Text("You can always choose a position manually. Scanning identifies a machine only when you scan it during that visit.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } header: {
                Text("Tracking")
            }

            Section {
                ForEach(app.positions.filter { !$0.isRetired }) { position in
                    NavigationLink {
                        PositionEditor(position: position)
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(position.name)
                            if let activity = position.usualActivity {
                                Text(activity.displayName)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                NavigationLink {
                    PositionEditor()
                } label: {
                    Label("Add position", systemImage: "plus.circle")
                }
            } header: {
                Text("Positions")
            } footer: {
                Text("Name an area or machine. Its activity history stays linked to this position if you rename it.")
            }

            if app.positions.contains(where: \.isRetired) {
                Section("Retired positions") {
                    ForEach(app.positions.filter(\.isRetired)) { position in
                        Text(position.name)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle("Positions & tracking")
    }
}

@MainActor
struct PositionEditor: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    let position: Zone?

    @State private var name: String
    @State private var usualActivityRaw: String
    @State private var machineCode: String
    @State private var showingScanner = false
    @State private var showingRetireConfirmation = false
    @State private var scannedCodePendingSave = false
    @State private var scanError: String?

    init(position: Zone? = nil, initialCode: String = "") {
        self.position = position
        _name = State(initialValue: position?.name ?? "")
        _usualActivityRaw = State(initialValue: position?.usualActivityRaw ?? "")
        _machineCode = State(initialValue: position?.machineCode ?? initialCode)
    }

    var body: some View {
        Form {
            Section("Position") {
                TextField("Name, such as Treadmill 3", text: $name)
                    .textInputAutocapitalization(.words)
                Picker("Usual activity", selection: $usualActivityRaw) {
                    Text("None").tag("")
                    ForEach(ActivityType.allCases, id: \.self) { activity in
                        Text(activity.displayName).tag(activity.rawValue)
                    }
                }
            }

            Section {
                TextField("Machine barcode or QR value", text: $machineCode)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if MachineCodeScanner.canScan {
                    Button {
                        showingScanner = true
                    } label: {
                        Label("Scan machine code", systemImage: "barcode.viewfinder")
                    }
                }
                let otherMatches = app.matchingPositions(for: machineCode)
                    .filter { $0.id != position?.id }
                if !otherMatches.isEmpty {
                    Text("This code is also linked to \(otherMatches.map(\.name).joined(separator: ", ")). Scanning it will ask which position you mean.")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
                if scannedCodePendingSave {
                    Label("Code captured. Tap Save position to keep it.", systemImage: "checkmark.circle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Machine code (optional)")
            } footer: {
                Text("Use an existing code on the machine. Some instruction codes identify a model shared by several machines.")
            }

            if let position, !position.isRetired {
                Section {
                    Button("Retire position", role: .destructive) {
                        showingRetireConfirmation = true
                    }
                }
            }
        }
        .navigationTitle(position == nil ? "Add position" : "Edit position")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            Button("Save position") {
                let activity = ActivityType(rawValue: usualActivityRaw)
                if app.savePosition(id: position?.id, name: name,
                                    usualActivity: activity, machineCode: machineCode) {
                    dismiss()
                }
            }
            .buttonStyle(.borderedProminent)
            .frame(maxWidth: .infinity)
            .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .padding()
            .background(.regularMaterial)
        }
        .sheet(isPresented: $showingScanner) {
            NavigationStack {
                MachineCodeScanner(onCode: { code in
                    machineCode = code
                    scannedCodePendingSave = true
                    showingScanner = false
                }, onError: { message in
                    scanError = message
                    showingScanner = false
                })
                .navigationTitle("Scan machine code")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { showingScanner = false }
                    }
                }
            }
        }
        .alert("Scanner unavailable", isPresented: Binding(
            get: { scanError != nil },
            set: { if !$0 { scanError = nil } }
        )) {
            Button("OK", role: .cancel) { scanError = nil }
        } message: {
            Text(scanError ?? "")
        }
        .confirmationDialog("Retire \(position?.name ?? "this position")?",
                            isPresented: $showingRetireConfirmation) {
            if let position {
                Button("Retire position", role: .destructive) {
                    app.retirePosition(position.id)
                    dismiss()
                }
            }
        } message: {
            Text("Past activity records will stay available.")
        }
    }
}
