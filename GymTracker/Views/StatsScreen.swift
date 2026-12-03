//
//  StatsScreen.swift
//  GymTracker
//
//  Personal analytics (two taps deep, FR-S4): streak with freeze indicator,
//  monthly rollup, day-of-week heatmap, personal bests as one-liners (FR-S6),
//  first-check-in projection (FR-S8), CSV export. No leaderboards (FR-S9).
//  All math lives in Reveal.swift / AppState.swift pure core.
//  Apple-only (SwiftUI / SwiftData).
//

import SwiftUI
import SwiftData
import UniformTypeIdentifiers
import OSLog

private enum SupportExportLog {
    static let logger = Logger(subsystem: "GymTracker", category: "SupportExport")
}

@MainActor
struct StatsScreen: View {
    @Environment(AppState.self) private var app
    @Query(sort: \Visit.checkInTime) private var visits: [Visit]
    @Query private var gyms: [Gym]
    @Query(sort: \ZoneEvent.startTime) private var zoneEvents: [ZoneEvent]

    private let calendar = Calendar.current

    var body: some View {
        let snapshots = visits.map(\.snapshot)
        let now = app.now
        let month = VisitStats.monthly(snapshots, containing: now, calendar: calendar)
        let streak = StreakCalculator.compute(visitDates: snapshots.map(\.checkInTime),
                                              today: now, calendar: calendar)
        let heat = VisitStats.weekdayHeatmap(snapshots, calendar: calendar)
        let bests = VisitStats.personalBests(snapshots, calendar: calendar)

        NavigationStack {
            List {
                if snapshots.isEmpty {
                    ContentUnavailableView("No visits yet",
                                           systemImage: "figure.strengthtraining.traditional",
                                           description: Text("Your first check-in starts everything."))
                } else {
                    Section {
                        HStack(alignment: .firstTextBaseline) {
                            Image(systemName: "flame.fill").foregroundStyle(.orange)
                            Text("\(streak.count)-day streak").font(.title2.bold())
                            Spacer()
                            Label(streak.freezeUsedThisMonth ? "Freeze used" : "1 freeze left",
                                  systemImage: "snowflake")
                                .font(.caption)
                                .foregroundStyle(streak.freezeUsedThisMonth ? Color.secondary : Color.cyan)
                        }
                        if let projection = Projection.message(visitsSoFar: month.visits, now: now, calendar: calendar),
                           month.visits <= 3 {
                            Text(projection).font(.callout).foregroundStyle(.secondary)
                        }
                    }

                    Section(now.formatted(.dateTime.month(.wide).year())) {
                        StatRow(title: "Visits", value: "\(month.visits)")
                        StatRow(title: "Total hours", value: String(format: "%.1f h", month.totalHours))
                        StatRow(title: "Average session",
                                value: month.averageSeconds.map(DurationMath.shortString) ?? "—")
                    }

                    Section("When you go") {
                        WeekdayHeatmap(counts: heat)
                        Text("Days with a check-in; multiple visits on one day count once.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Section("Personal bests") {
                        if let longest = bests.longestSession, let d = longest.duration {
                            Label("Longest session: \(DurationMath.shortString(d)) on \(longest.checkInTime.formatted(date: .abbreviated, time: .omitted))",
                                  systemImage: "trophy.fill")
                        }
                        if let early = bests.earliestCheckIn {
                            Label("Earliest check-in: \(early.checkInTime.formatted(date: .omitted, time: .shortened))",
                                  systemImage: "sunrise.fill")
                        }
                        if bests.longestStreak > 0 {
                            Label("Longest streak: \(bests.longestStreak) days", systemImage: "flame")
                        }
                    }

                    Section("Visit history") {
                        NavigationLink {
                            VisitHistoryScreen()
                        } label: {
                            Label("Review visits and activities", systemImage: "clock.arrow.circlepath")
                        }
                    }

                    Section("Export") {
                        ShareLink(item: CSVFile(text: CSVExport.visits(snapshots, gymName: gymName)),
                                  preview: SharePreview("gym_visits.csv")) {
                            Label("Export visits (CSV)", systemImage: "square.and.arrow.up")
                        }
                        ShareLink(item: ZoneEventsCSVFile(text: CSVExport.zoneEvents(zoneEvents.map(\.snapshot))),
                                  preview: SharePreview("gym_zone_events.csv")) {
                            Label("Export zone events (CSV)", systemImage: "square.and.arrow.up")
                        }
                    }
                }

                Section("Learn Mode") {
                    NavigationLink {
                        LearnModeHistoryScreen()
                    } label: {
                        Label("Review Learn Mode reports", systemImage: "waveform.path")
                    }
                }

                Section("Support") {
                    NavigationLink {
                        SupportDiagnosticsScreen()
                    } label: {
                        Label("Share diagnostic report", systemImage: "square.and.arrow.up")
                    }
                }
            }
            .navigationTitle("Stats")
        }
    }

    private func gymName(_ id: UUID) -> String {
        gyms.first { $0.id == id }?.name ?? "Gym"
    }
}

@MainActor
private struct SupportDiagnosticsScreen: View {
    @Environment(\.modelContext) private var context
    @State private var range: ReportRange = .lastSevenDays
    @State private var preparedFile: SupportJSONFile?
    @State private var reportSummary: String?
    @State private var errorMessage: String?

    private enum ReportRange: String, CaseIterable, Identifiable {
        case lastSevenDays = "Last 7 days"
        case allSaved = "All saved history"

        var id: Self { self }
        var start: Date? {
            self == .lastSevenDays ? Date().addingTimeInterval(-7 * 86_400) : nil
        }
    }

    var body: some View {
        Form {
            Section("Report contents") {
                Text("Includes saved app events, visit times, activity types, FTMS event stages, and Learn Mode summaries.")
                Text("Excludes membership cards, notes, exact locations, machine identifiers, and raw Bluetooth bytes. The report stays on this phone until you choose where to share it.")
                    .foregroundStyle(.secondary)
            }

            Section("Create report") {
                Picker("Time range", selection: $range) {
                    ForEach(ReportRange.allCases) { option in
                        Text(option.rawValue).tag(option)
                    }
                }
                Button {
                    prepareReport()
                } label: {
                    Label("Prepare JSON report", systemImage: "doc.text")
                }
                if let errorMessage {
                    Text(errorMessage).foregroundStyle(.red)
                }
                if let preparedFile {
                    if let reportSummary {
                        Text(reportSummary)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    ShareLink(item: preparedFile,
                              preview: SharePreview("gymtracker_diagnostics.json")) {
                        Label("Share report via Mail, Messages, or another app",
                              systemImage: "square.and.arrow.up")
                    }
                }
            }
        }
        .navigationTitle("Diagnostic report")
        .onAppear {
            SupportExportLog.logger.info("support_export_ready")
        }
        .onChange(of: range) { _, _ in
            preparedFile = nil
            reportSummary = nil
            errorMessage = nil
        }
    }

    private func prepareReport() {
        SupportExportLog.logger.info("support_export_requested range=\(range.rawValue, privacy: .public)")
        preparedFile = nil
        reportSummary = nil
        errorMessage = nil
        do {
            let analytics = try context.fetch(FetchDescriptor<AnalyticsEvent>())
            let visits = try context.fetch(FetchDescriptor<Visit>())
            let activities = try context.fetch(FetchDescriptor<ZoneEvent>())
            let ftms = try FTMSCaptureStore(url: FTMSCaptureStore.defaultURL).loadAll()
            let learn = try LearnSessionStore(url: LearnSessionStore.defaultURL).load()
            SupportExportLog.logger.info("support_export_inputs_loaded analytics=\(analytics.count) visits=\(visits.count) activities=\(activities.count) ftms=\(ftms.count) learn=\(learn.count)")

            let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"
            let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "unknown"
            let report = SupportDiagnosticReport.build(
                analytics: analytics.map {
                    AnalyticsRecord(timestamp: $0.timestamp, eventName: $0.eventName,
                                    payload: $0.payloadDictionary)
                },
                visits: visits.map(\.snapshot), activities: activities.map(\.snapshot),
                ftms: ftms, learnSessions: learn, from: range.start,
                generatedAt: .now, appVersion: "\(version) (\(build))")
            let data = try report.encodedJSON()
            preparedFile = SupportJSONFile(data: data)
            reportSummary = "Ready: \(report.analytics.count) app events, \(report.visits.count) visits, \(report.activities.count) activities, \(report.ftms.count) FTMS events, and \(report.learnMode.count) Learn Mode sessions."
            SupportExportLog.logger.info("support_export_prepared bytes=\(data.count)")
        } catch {
            errorMessage = "Could not prepare the report (error \((error as NSError).code)). Saved data was not changed."
            SupportExportLog.logger.error("support_export_failed code=\((error as NSError).code)")
        }
    }
}

private struct SupportJSONFile: Transferable {
    let data: Data

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .json) { file in
            file.data
        }
        .suggestedFileName("gymtracker_diagnostics.json")
    }
}

@MainActor
private struct StatRow: View {
    let title: String
    let value: String
    var body: some View {
        HStack {
            Text(title)
            Spacer()
            Text(value).monospacedDigit().foregroundStyle(.secondary)
        }
    }
}

@MainActor
private struct WeekdayHeatmap: View {
    let counts: [Int]   // index 0 = Sunday
    private let labels = ["S", "M", "T", "W", "T", "F", "S"]

    var body: some View {
        let levels = VisitStats.heatLevels(counts)
        HStack(spacing: 6) {
            ForEach(0..<7, id: \.self) { i in
                VStack(spacing: 4) {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color.accentColor.opacity(levels[i] == 0 ? 0.08 : 0.2 + 0.2 * Double(levels[i])))
                        .frame(height: 36)
                        .overlay(Text("\(counts[i])").font(.caption2.monospacedDigit()))
                    Text(labels[i]).font(.caption2).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(Reveal.weekdayNames[i]): \(counts[i]) gym days")
            }
        }
        .padding(.vertical, 4)
    }
}

/// Transferable wrapper so ShareLink exports a real .csv file.
struct CSVFile: Transferable {
    let text: String
    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .commaSeparatedText) { file in
            Data(file.text.utf8)
        }
        .suggestedFileName("gym_visits.csv")
    }
}

struct ZoneEventsCSVFile: Transferable {
    let text: String

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .commaSeparatedText) { file in
            Data(file.text.utf8)
        }
        .suggestedFileName("gym_zone_events.csv")
    }
}
