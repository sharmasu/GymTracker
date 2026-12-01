import Foundation

/// A proposed workout template. Values absent from the user's text stay nil until reviewed.
struct WorkoutDraft: Identifiable, Codable, Equatable {
    enum Setting: String, Codable {
        case treadmill
        case track
        case weightArea
        case other
    }

    enum Equipment: String, Codable {
        case none
        case kettlebells
        case optionalKettlebells
    }

    var id: UUID = UUID()
    var name: String
    var originalDescription: String
    var positionID: UUID?
    var setting: Setting
    var equipment: Equipment
    var durationMinutes: Int?
    var intervalMinutes: Int?
    var inclineUpPoints: Int?
    var inclineDownPoints: Int?
    var maximumIncline: Int?
    var weightAmount: Double?
    var weightUnit: String?
}

enum WorkoutDraftParser {
    static func parse(name: String, description: String) -> WorkoutDraft {
        let lower = description.lowercased()
        let setting: WorkoutDraft.Setting
        if lower.contains("treadmill") {
            setting = .treadmill
        } else if lower.contains("track") {
            setting = .track
        } else if lower.contains("weight") {
            setting = .weightArea
        } else {
            setting = .other
        }

        let equipment: WorkoutDraft.Equipment
        let mentionsKettlebells = lower.contains("kettlebell") || lower.contains("kettle bell")
        if mentionsKettlebells && lower.contains("without weight") {
            equipment = .optionalKettlebells
        } else if mentionsKettlebells {
            equipment = .kettlebells
        } else {
            equipment = .none
        }

        let weight = weightValue(in: lower)
        return WorkoutDraft(
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            originalDescription: description,
            positionID: nil,
            setting: setting,
            equipment: equipment,
            durationMinutes: number(after: #"(?:for|lasts?|total(?: of)?)\s+(\d+)\s*(?:mins?|minutes?)\b"#, in: lower),
            intervalMinutes: number(after: #"every\s+(\d+)\s*(?:mins?|minutes?)\b"#, in: lower),
            inclineUpPoints: number(after: #"(?:raise|increase)\b[^.!?]{0,40}?\bby\s+(\d+)\s*(?:points?)?"#, in: lower),
            inclineDownPoints: number(after: #"(?:reduce|decrease|lower)\b[^.!?]{0,40}?\bby\s+(\d+)\s*(?:points?)?"#, in: lower),
            maximumIncline: number(after: #"(?:max(?:imum)?\s+incline|incline\s+max(?:imum)?)\s*(?:of|at|=|:)?\s*(\d+)"#, in: lower),
            weightAmount: weight?.amount,
            weightUnit: weight?.unit
        )
    }

    private static func weightValue(in text: String) -> (amount: Double, unit: String)? {
        let pattern = #"\b(\d+(?:\.\d+)?)\s*(lb|lbs|kg|kilograms?)\b"#
        guard let expression = try? NSRegularExpression(pattern: pattern),
              let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let amountRange = Range(match.range(at: 1), in: text),
              let unitRange = Range(match.range(at: 2), in: text),
              let amount = Double(text[amountRange]) else { return nil }
        let unit = text[unitRange].hasPrefix("lb") ? "lb" : "kg"
        return (amount, unit)
    }

    private static func number(after pattern: String, in text: String) -> Int? {
        guard let expression = try? NSRegularExpression(pattern: pattern),
              let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return Int(text[range])
    }
}

/// Uses a separate JSON file so adding drafts does not migrate the saved visit database.
struct WorkoutDraftStore {
    var url: URL

    static var defaultURL: URL {
        URL.applicationSupportDirectory.appending(path: "WorkoutDrafts.json")
    }

    func load() throws -> [WorkoutDraft] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try JSONDecoder().decode([WorkoutDraft].self, from: Data(contentsOf: url))
    }

    func save(_ drafts: [WorkoutDraft]) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(drafts)
        try data.write(to: url, options: .atomic)
    }
}
