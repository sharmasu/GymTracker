import SwiftUI
import OSLog

private enum LiveFTMSLog {
    static let logger = Logger(subsystem: "GymTracker", category: "LiveFTMS")
}

@MainActor
struct LiveFTMSCaptureScreen: View {
    let machineID: UUID
    let machineName: String
    let scanner: FTMSScanner
    let onDone: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AppStorage("ftmsDisplayUnits") private var unitPreference = FTMSDisplayUnits.metric.rawValue
    @State private var selectedRecord: FTMSCaptureRecord?

    private var units: FTMSDisplayUnits {
        FTMSDisplayUnits(rawValue: unitPreference) ?? .metric
    }

    private var records: [FTMSCaptureRecord] {
        scanner.liveFeed.machineID == machineID ? scanner.liveFeed.records : []
    }

    private var summary: FTMSTreadmillSummary {
        FTMSTreadmillSummary(records: records)
    }

    private var latestTreadmillRecord: FTMSCaptureRecord? {
        records.last { $0.event == "value" && $0.characteristic == "2ACD" }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    statusCard
                    readings
                    events
                }
                .padding()
            }
            .navigationTitle(machineName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done", action: onDone)
                }
            }
            .safeAreaInset(edge: .bottom) {
                HStack {
                    if scanner.capturingID == machineID {
                        Button("Stop capture") {
                            LiveFTMSLog.logger.info("live_ftms_stop_requested")
                            scanner.stopCapture()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    Spacer()
                    Button("Raw data") {
                        selectedRecord = latestTreadmillRecord ?? records.last
                        LiveFTMSLog.logger.info("live_ftms_raw_data_opened")
                    }
                    .buttonStyle(.bordered)
                    .disabled(records.isEmpty)
                }
                .padding()
                .background(.regularMaterial)
            }
            .sheet(item: $selectedRecord) { record in
                NavigationStack {
                    List {
                        LabeledContent("Event", value: eventTitle(record))
                        LabeledContent("Time", value: record.time.formatted(date: .abbreviated,
                                                                           time: .standard))
                        LabeledContent("Characteristic", value: record.characteristicName)
                        if let detail = record.detail {
                            Section("Details") {
                                Text(detail).textSelection(.enabled)
                            }
                        }
                        if let hex = record.valueHex {
                            Section("Original bytes") {
                                Text(hex)
                                    .font(.body.monospaced())
                                    .textSelection(.enabled)
                            }
                        }
                    }
                    .navigationTitle("Event details")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Done") { selectedRecord = nil }
                        }
                    }
                }
            }
            .onAppear {
                LiveFTMSLog.logger.info("live_ftms_screen_ready")
            }
            .onChange(of: summary.count) { _, count in
                if count == 1 {
                    LiveFTMSLog.logger.info("live_ftms_first_treadmill_value_visible")
                }
            }
            .onChange(of: summary.latestReading?.isStandardLength) { _, isStandardLength in
                if isStandardLength == false {
                    LiveFTMSLog.logger.info("live_ftms_packet_length_warning")
                }
            }
            .onChange(of: unitPreference) { _, value in
                LiveFTMSLog.logger.info("live_ftms_units_changed units=\(value, privacy: .public)")
            }
        }
    }

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let age = latestTreadmillRecord.map {
                    context.date.timeIntervalSince($0.time)
                }
                let receiving = scanner.capturingID == machineID
                    && age.map { $0 >= 0 && $0 < 5 } == true
                Label(receiving ? "Receiving treadmill data"
                      : scanner.capturingID == machineID ? "Waiting for treadmill data"
                      : scanner.verifyingID == machineID ? "Connecting to machine"
                      : "Capture stopped",
                      systemImage: receiving ? "waveform.path" : "circle.dotted")
                    .font(.headline)
                    .foregroundStyle(receiving ? .green : .primary)
            }
            Text(scanner.status)
                .font(.footnote)
                .foregroundStyle(.secondary)
            if let latestTreadmillRecord {
                Text("Last treadmill update: \(latestTreadmillRecord.time.formatted(date: .omitted, time: .standard))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let code = scanner.captureSaveErrorCode {
                Text("Saving failed (code \(code)). This event remains visible here; the saved log may be incomplete.")
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
    }

    private var readings: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Treadmill readings")
                .font(.title2.bold())
            FTMSUnitPicker()

            let reading = summary.latestReading
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10),
                                     count: dynamicTypeSize.isAccessibilitySize ? 1 : 2),
                      spacing: 10) {
                metric("Current speed", number(reading?.speedKPH.map(units.speed(fromKPH:)), digits: 2),
                       units.speedSymbol)
                metric("Incline", number(reading?.inclinePercent, digits: 1), "%")
                metric("Session distance", reading?.distanceMeters.map {
                    number(units.distance(fromMeters: Double($0)), digits: 3)
                } ?? "—", units.distanceSymbol)
                metric("Average speed", number(reading?.averageSpeedKPH.map(units.speed(fromKPH:)), digits: 2),
                       units.speedSymbol)
                metric("Elapsed time", duration(reading?.elapsedSeconds),
                       reading?.elapsedIsInferred == true ? "likely timer" : "")
                metric("Elevation gain", number(reading?.positiveElevationMeters.map(units.elevation(fromMeters:)),
                                                 digits: 1), units.elevationSymbol)
            }

            Label(reading?.heartRateBPM.map { "Heart rate: \($0) bpm" }
                  ?? "Heart rate unavailable — no reliable reading",
                  systemImage: "heart")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            if reading?.isStandardLength == false {
                Label("This machine's packet is shorter than its FTMS flags indicate. Heart rate, pace, and calories are not trusted.",
                      systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
            if summary.count == 0 {
                Text("Waiting for the first treadmill data event. Connection steps will appear below.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Text("Distance, average speed, and elevation are machine session totals and may include activity before this capture.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var events: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Events").font(.title2.bold())
                Spacer()
                Text("Latest \(records.count)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if records.isEmpty {
                ContentUnavailableView("No events yet", systemImage: "waveform.path",
                                       description: Text("The capture request, connection steps, and machine values will appear here."))
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(Array(records.reversed())) { record in
                        Button {
                            selectedRecord = record
                            LiveFTMSLog.logger.info("live_ftms_event_opened")
                        } label: {
                            HStack(alignment: .top, spacing: 10) {
                                Text(record.time.formatted(date: .omitted, time: .standard))
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(eventTitle(record))
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    if record.event == "value", record.characteristic == "2ACD",
                                       let reading = record.valueHex.flatMap(FTMSTreadmillReading.init(hex:)) {
                                        Text("Speed \(number(reading.speedKPH.map(units.speed(fromKPH:)), digits: 2)) \(units.speedSymbol) · Distance \(number(reading.distanceMeters.map { units.distance(fromMeters: Double($0)) }, digits: 3)) \(units.distanceSymbol)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    } else if let detail = record.detail {
                                        Text(detail)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(2)
                                    }
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 10)
                        }
                        .buttonStyle(.plain)
                        Divider()
                    }
                }
            }
        }
    }

    private func metric(_ title: String, _ value: String, _ unit: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title2.bold()).minimumScaleFactor(0.75)
            if !unit.isEmpty {
                Text(unit).font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 78, alignment: .leading)
        .padding(12)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .combine)
    }

    private func number(_ value: Double?, digits: Int) -> String {
        guard let value else { return "—" }
        return value.formatted(.number.precision(.fractionLength(digits)))
    }

    private func duration(_ seconds: Int?) -> String {
        guard let seconds else { return "—" }
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    private func eventTitle(_ record: FTMSCaptureRecord) -> String {
        if record.event == "value" {
            return "\(record.characteristicName) received"
        }
        return record.event.replacingOccurrences(of: "_", with: " ").capitalized
    }
}

struct FTMSUnitPicker: View {
    @AppStorage("ftmsDisplayUnits") private var unitPreference = FTMSDisplayUnits.metric.rawValue

    var body: some View {
        Picker("Units", selection: $unitPreference) {
            Text("Metric").tag(FTMSDisplayUnits.metric.rawValue)
            Text("Miles / mph").tag(FTMSDisplayUnits.imperial.rawValue)
        }
        .pickerStyle(.segmented)
        .accessibilityLabel("FTMS display units")
    }
}
