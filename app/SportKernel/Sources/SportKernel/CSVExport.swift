import Foundation

public enum CSVValue: Sendable, Equatable {
    case empty
    case text(String)
    case int(Int64)
    case number(Double)
    case flag(Bool)
    case date(Date)

    public static func opt(_ v: Double?) -> CSVValue { v.map { .number($0) } ?? .empty }
    public static func opt(_ v: Int?) -> CSVValue { v.map { .int(Int64($0)) } ?? .empty }
    public static func opt(_ v: Int64?) -> CSVValue { v.map { .int($0) } ?? .empty }
    public static func opt(_ v: String?) -> CSVValue { v.map { .text($0) } ?? .empty }
    public static func opt(_ v: UUID?) -> CSVValue { v.map { .text($0.uuidString) } ?? .empty }
    public static func opt(_ v: Date?) -> CSVValue { v.map { .date($0) } ?? .empty }
}

public struct CSVTable: Sendable, Equatable {
    public let name: String
    public let columns: [String]
    public private(set) var rows: [[CSVValue]] = []

    public init(name: String, columns: [String]) { self.name = name; self.columns = columns }

    public mutating func append(_ row: [CSVValue]) {
        precondition(row.count == columns.count, "\(name) 需要 \(columns.count) 列，给了 \(row.count) 列")
        rows.append(row)
    }

    static func field(_ v: CSVValue) -> String {
        switch v {
        case .empty: return ""
        case .int(let i): return String(i)
        case .flag(let b): return b ? "true" : "false"
        case .number(let d): return d.isFinite ? (d == d.rounded() && abs(d) < 1e15 ? String(Int64(d)) : String(d)) : ""
        case .date(let d): return ISO8601.string(d)
        case .text(let raw):
            // 防止表格软件把文本当公式执行。
            let s = raw.first.map { "=+-@\t\r".contains($0) } == true ? "'" + raw : raw
            guard s.contains(where: { $0 == "," || $0 == "\"" || $0.isNewline }) else { return s }
            return "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
    }

    /// UTF-8、逗号分隔、首行字段名、CRLF 换行。
    public func encoded() -> Data {
        var s = columns.joined(separator: ",") + "\r\n"
        for r in rows { s += r.map(CSVTable.field).joined(separator: ",") + "\r\n" }
        return Data(s.utf8)
    }
}

public enum ISO8601 {
    public static func string(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        f.timeZone = TimeZone(identifier: "UTC")
        return f.string(from: d)
    }
}

/// 七张业务表的列定义（技术规范 §3.4）。
public enum CSVSchema {
    public static let accuracyNote = "estimate-unverified"

    public static let workouts = ["workoutID", "startedAt", "endedAt", "timeZone", "bodyMassKg", "volumeKg", "warmupVolumeKg", "notes", "accuracyStatus"]
    public static let sets = ["setID", "workoutID", "workoutExerciseID", "exerciseID", "exerciseName", "variant", "order", "loadKg", "reps", "isWarmup", "isMaximalIntent",
                              "isSuccessful", "rpe", "rir", "includeInLVP", "velocityMetric", "velocityLossMetric", "velocityLossThresholdPct", "lastVelocityLossPct",
                              "maxVelocityLossPct", "estimateProfileID", "estimateGrade", "estimateRejection", "recordingID", "assetID", "sourceTimescale",
                              "trimStartTick", "trimEndTick", "isManuallyEdited", "revisionID", "accuracyStatus"]
    public static let reps = ["repID", "setID", "recordingID", "index", "source", "status", "exclusion", "issues", "movementStartTick", "concentricStartLowerTick",
                              "concentricStartUpperTick", "concentricStartFraction", "concentricEndLowerTick", "concentricEndUpperTick", "concentricEndFraction",
                              "propulsionEndLowerTick", "propulsionEndUpperTick", "propulsionEndFraction", "timescale", "mcvMps", "mpvMps", "mpvQuality", "propulsionBranch",
                              "minAccelerationMps2", "bandMps2", "positionNoiseM", "pcvMps", "romM", "durationS", "velocityLossPct", "announcedMetric", "announcedMps",
                              "announcementRetracted", "isManuallyEdited", "algorithmVersion", "accuracyStatus"]
    public static let assessments = ["assessmentID", "date", "timeZone", "protocol", "protocolVersion", "bodyMassKg", "heightM", "legLengthM", "squatStartHeightM", "inputs",
                                     "primaryScore", "unit", "mean", "validCount", "isManuallyEdited", "accuracyStatus"]
    public static let trials = ["trialID", "assessmentID", "mediaAssetID", "index", "timescale", "startTick", "endTick", "touchdownBeforeTick", "touchdownAfterTick", "touchdownS",
                                "takeoffBeforeTick", "takeoffAfterTick", "takeoffS", "landingBeforeTick", "landingAfterTick", "landingS", "extraLoadKg", "boxHeightM", "side",
                                "isIncluded", "heightM", "flightTimeS", "contactTimeS", "rsiMps", "isValid", "issues", "accuracyStatus"]
    public static let body = ["measurementID", "measuredAt", "timeZone", "bodyMassKg", "notes"]
    public static let profiles = ["profileID", "workoutID", "exerciseID", "metric", "includedPoints", "excludedPoints", "spanKg", "mvtOrigin", "mvtLowMps", "mvtHighMps",
                                  "personalMVTRecords", "slope", "intercept", "r2", "rawEstimatesKg", "estimateKg", "estimateLowKg", "estimateHighKg", "estimateGrade",
                                  "isLowClipped", "rejection", "computedAt", "configVersion", "algorithmVersion", "accuracyStatus"]

    public static func emptyTables() -> [CSVTable] {
        [("workouts", workouts), ("sets", sets), ("reps", reps), ("assessments", assessments), ("assessment_trials", trials),
         ("body_measurements", body), ("lvp_profiles", profiles)].map { CSVTable(name: $0.0 + ".csv", columns: $0.1) }
    }
}
