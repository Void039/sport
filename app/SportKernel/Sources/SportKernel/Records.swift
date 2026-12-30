import Foundation

/// 力量纪录的输入。已撤销、失效或参考估值不得传入正式字段。
public struct StrengthEntry: Sendable, Equatable {
    public var setID: UUID
    public var exerciseKey: String
    public var date: Date
    public var load: Load
    public var isConfirmed: Bool
    public var isSuccessful: Bool
    /// 计入的次数。
    public var repCount: Int
    /// 有效 MPV，按次序。
    public var mpv: [(repID: UUID, value: Double)]

    public init(setID: UUID, exerciseKey: String, date: Date, load: Load, isConfirmed: Bool, isSuccessful: Bool, repCount: Int, mpv: [(repID: UUID, value: Double)]) {
        self.setID = setID
        self.exerciseKey = exerciseKey
        self.date = date
        self.load = load
        self.isConfirmed = isConfirmed
        self.isSuccessful = isSuccessful
        self.repCount = repCount
        self.mpv = mpv
    }
    public static func == (a: Self, b: Self) -> Bool { a.setID == b.setID && a.load == b.load && a.date == b.date }
}

public struct EstimateEntry: Sendable, Equatable {
    public var profileID: UUID
    public var exerciseKey: String
    public var date: Date
    public var kg: Double
    public var grade: EstimateGrade
    public init(profileID: UUID, exerciseKey: String, date: Date, kg: Double, grade: EstimateGrade) {
        self.profileID = profileID
        self.exerciseKey = exerciseKey
        self.date = date
        self.kg = kg
        self.grade = grade
    }
}

public struct StrengthRecords: Sendable, Equatable {
    public struct Mark: Sendable, Equatable {
        public var value: Double
        public var date: Date
        public var sourceID: UUID
    }
    public var bestEstimate: Mark?
    public var heaviestLoad: Mark?
    public var fastestByLoad: [Load: Mark] = [:]

    /// 每次都从仍然有效的来源重新选取，并列保留最早的一条。
    public static func compute(exerciseKey: String, sets: [StrengthEntry], estimates: [EstimateEntry]) -> StrengthRecords {
        var out = StrengthRecords()
        for e in estimates.filter({ $0.exerciseKey == exerciseKey && $0.grade == .formal && $0.kg.isFinite && $0.kg > 0 }).sorted(by: { $0.date < $1.date })
        where out.bestEstimate == nil || e.kg > out.bestEstimate!.value + Tolerance.value {
            out.bestEstimate = Mark(value: e.kg, date: e.date, sourceID: e.profileID)
        }
        for s in sets.filter({ $0.exerciseKey == exerciseKey && $0.isConfirmed }).sorted(by: { $0.date < $1.date }) {
            if s.isSuccessful, s.repCount > 0, s.load.grams > 0, out.heaviestLoad == nil || s.load.kilograms > out.heaviestLoad!.value + Tolerance.value {
                out.heaviestLoad = Mark(value: s.load.kilograms, date: s.date, sourceID: s.setID)
            }
            for m in s.mpv where m.value.isFinite && m.value > 0 {
                if let old = out.fastestByLoad[s.load], m.value <= old.value + Tolerance.value { continue }
                out.fastestByLoad[s.load] = Mark(value: m.value, date: s.date, sourceID: m.repID)
            }
        }
        return out
    }
}
