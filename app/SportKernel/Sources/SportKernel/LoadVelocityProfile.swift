import Foundation

/// 进入负荷速度剖面的一个单次。
public struct ProfileRep: Sendable, Equatable {
    public var id: UUID
    public var mcv: Double?
    public var mpv: Double?
    public init(id: UUID, mcv: Double?, mpv: Double?) { self.id = id; self.mcv = mcv; self.mpv = mpv }
    func value(_ m: VelocityMetric) -> Double? { m == .mcv ? mcv : mpv }
}

public struct ProfileSet: Sendable, Equatable {
    public var id: UUID
    public var load: Load
    public var isConfirmed: Bool
    public var isSuccessful: Bool
    public var isWarmup: Bool
    /// 热身组只有勾选“全力向心”才纳入。
    public var isMaximalIntent: Bool
    public var includeInProfile: Bool
    /// 按时间先后排列，只含速度可用的单次。
    public var reps: [ProfileRep]

    public init(id: UUID = UUID(), load: Load, isConfirmed: Bool = true, isSuccessful: Bool = true, isWarmup: Bool = false,
                isMaximalIntent: Bool = false, includeInProfile: Bool = true, reps: [ProfileRep]) {
        self.id = id
        self.load = load
        self.isConfirmed = isConfirmed
        self.isSuccessful = isSuccessful
        self.isWarmup = isWarmup
        self.isMaximalIntent = isMaximalIntent
        self.includeInProfile = includeInProfile
        self.reps = reps
    }
}

public enum ProfileRejection: String, Error, Sendable, Codable, CaseIterable {
    case noEligibleSets, tooFewLoads, insufficientSpan, degenerate, poorFit, badSlope
    case missingMVT, badEstimate, belowCompletedLoad, extrapolationLimit

    public var explanation: String {
        switch self {
        case .noEligibleSets: "本次训练没有可纳入的组"
        case .tooFewLoads: "清洗后不足 3 个不同重量"
        case .insufficientSpan: "重量跨度不够，需达到 15 kg 或最重负荷的 20%"
        case .degenerate: "数据无法拟合"
        case .poorFit: "速度与重量的线性关系太弱"
        case .badSlope: "速度随重量的变化超出合理范围"
        case .missingMVT: "没有最低速度阈值（MVT）。可在动作详情里录入"
        case .badEstimate: "外推结果不成立"
        case .belowCompletedLoad: "估值低于已经完成的重量，请核对动作质量和 MVT"
        case .extrapolationLimit: "外推超过最重负荷的 1.6 倍，结果不可靠"
        }
    }
}

public enum ProfilePointExclusion: String, Sendable, Codable {
    case unconfirmed, unsuccessful, warmupNotMaximal, optedOut, noVelocity, mpvUncertain, slowerDuplicate, nonMonotonic
    public var explanation: String {
        switch self {
        case .unconfirmed: "尚未确认"
        case .unsuccessful: "未成功完成"
        case .warmupNotMaximal: "热身组未勾选全力向心"
        case .optedOut: "已选择不纳入"
        case .noVelocity: "没有有效速度"
        case .mpvUncertain: "MPV 判定不确定"
        case .slowerDuplicate: "同重量有更快的一次"
        case .nonMonotonic: "比更重的负荷还慢，已从拟合中剔除"
        }
    }
}

public struct ProfilePoint: Sendable, Codable, Equatable {
    public var load: Load
    public var velocity: Double
    public var setID: UUID
    public var repID: UUID
}

public struct ProfileLine: Sendable, Codable, Equatable {
    public var slope: Double
    public var intercept: Double
    public var r2: Double
    public func velocity(at kg: Double) -> Double { slope * kg + intercept }
}

public enum MVTOrigin: String, Sendable, Codable { case personal, reference }
public enum EstimateGrade: String, Sendable, Codable { case formal, reference }

public struct MVTInput: Sendable, Codable, Equatable {
    public var metric: VelocityMetric
    public var low: Double
    public var high: Double
    public var origin: MVTOrigin
    public var personalRecordCount: Int
    /// 个人值全部由本应用测得时才可能成为正式估值。
    public var isAppMeasured: Bool

    public init(metric: VelocityMetric, low: Double, high: Double, origin: MVTOrigin, personalRecordCount: Int = 0, isAppMeasured: Bool = true) {
        self.metric = metric
        self.low = low
        self.high = high
        self.origin = origin
        self.personalRecordCount = personalRecordCount
        self.isAppMeasured = isAppMeasured
    }
    public var grade: EstimateGrade { origin == .personal && personalRecordCount >= 2 && isAppMeasured ? .formal : .reference }
}

/// 个人 MVT 的一条记录。同一训练日只计一条。
public struct PersonalMVTRecord: Sendable, Codable, Equatable, Identifiable {
    public var id: UUID
    public var metric: VelocityMetric
    public var value: Double
    /// 训练日，形如 2026-12-31，按训练时区。
    public var day: String
    public var sourceRepID: UUID?
    /// 手动录入时的来源说明。
    public var manualSource: String?

    public init(id: UUID = UUID(), metric: VelocityMetric, value: Double, day: String, sourceRepID: UUID? = nil, manualSource: String? = nil) {
        self.id = id
        self.metric = metric
        self.value = value
        self.day = day
        self.sourceRepID = sourceRepID
        self.manualSource = manualSource
    }
    public var isAppMeasured: Bool { sourceRepID != nil }
}

public enum MVTResolver {
    /// 个人值优先。应用测得的记录达到两个训练日时只用它们取平均；否则用已有个人记录；都没有时用参考值。
    public static func resolve(metric: VelocityMetric, personal: [PersonalMVTRecord], reference: ReferenceMVT?) -> MVTInput? {
        let usable = personal.filter { $0.metric == metric && $0.value.isFinite && $0.value > 0 }
        func daily(_ r: [PersonalMVTRecord]) -> [Double] {
            var seen = Set<String>(), out: [Double] = []
            for x in r where seen.insert(x.day).inserted { out.append(x.value) }
            return out
        }
        let measured = daily(usable.filter(\.isAppMeasured))
        if measured.count >= 2 || (!measured.isEmpty && usable.allSatisfy(\.isAppMeasured)) {
            let v = Stats.mean(measured)
            return MVTInput(metric: metric, low: v, high: v, origin: .personal, personalRecordCount: measured.count)
        }
        let all = daily(usable)
        if !all.isEmpty {
            let v = Stats.mean(all)
            return MVTInput(metric: metric, low: v, high: v, origin: .personal, personalRecordCount: all.count, isAppMeasured: false)
        }
        guard let reference, reference.low > 0 else { return nil }
        return MVTInput(metric: metric, low: reference.low, high: reference.high, origin: .reference)
    }
}

public struct ProfileEstimate: Sendable, Codable, Equatable {
    public var lowKg: Double
    public var highKg: Double
    public var grade: EstimateGrade
    /// 下限取了已完成负荷。
    public var isLowClipped: Bool
    public var mvt: MVTInput
    public var isRange: Bool { highKg - lowKg > Tolerance.value }
    /// 只有正式估值可以刷新纪录。
    public var canSetRecord: Bool { grade == .formal }
}

public struct LoadVelocityResult: Sendable, Codable, Equatable {
    public struct Excluded: Sendable, Codable, Equatable {
        public var setID: UUID
        public var repID: UUID?
        public var reason: ProfilePointExclusion
    }
    public var metric: VelocityMetric
    public var points: [ProfilePoint]
    public var excluded: [Excluded]
    public var spanKg: Double?
    public var line: ProfileLine?
    /// 每个 MVT 取值对应的原始外推值，未截断。
    public var rawEstimatesKg: [Double]
    public var estimate: ProfileEstimate?
    public var rejection: ProfileRejection?
    public var suggestsLighterLoad: Bool
    public var algorithmVersion: String
}

/// 负荷速度剖面与 e1RM 的唯一判定表（技术规范 §2.1 第 5 节）。
public struct LoadVelocityEngine: Sendable {
    public var metric: VelocityMetric
    public var slopeRange: ClosedRange<Double>
    public init(metric: VelocityMetric = .mpv, slopeRange: ClosedRange<Double> = ExerciseCatalog.defaultSlopeRange) {
        self.metric = metric
        self.slopeRange = slopeRange
    }

    public static func spanIsEnough(minimum: Load, maximum: Load) -> Bool {
        let span = maximum.grams - minimum.grams
        return span >= 15000 || 5 * span >= maximum.grams
    }

    public func evaluate(_ sets: [ProfileSet], mvt: MVTInput?) -> LoadVelocityResult {
        var out = LoadVelocityResult(metric: metric, points: [], excluded: [], spanKg: nil, line: nil, rawEstimatesKg: [], estimate: nil,
                                     rejection: nil, suggestsLighterLoad: false, algorithmVersion: AlgorithmConfig.current.version)
        func reject(_ r: ProfileRejection) -> LoadVelocityResult { out.rejection = r; return out }

        // 1、2　入选与同重量取最快。
        var best: [Load: ProfilePoint] = [:]
        for s in sets {
            let blocked: ProfilePointExclusion? = !s.isConfirmed ? .unconfirmed : !s.isSuccessful ? .unsuccessful
                : !s.includeInProfile ? .optedOut : s.isWarmup && !s.isMaximalIntent ? .warmupNotMaximal : nil
            if let blocked { out.excluded.append(.init(setID: s.id, repID: nil, reason: blocked)); continue }
            for r in s.reps {
                guard let v = r.value(metric), v.isFinite, v > 0 else {
                    let uncertain = metric == .mpv && r.mcv != nil
                    out.excluded.append(.init(setID: s.id, repID: r.id, reason: uncertain ? .mpvUncertain : .noVelocity))
                    continue
                }
                let p = ProfilePoint(load: s.load, velocity: v, setID: s.id, repID: r.id)
                if let old = best[s.load] {
                    let loser = v > old.velocity ? old : p
                    out.excluded.append(.init(setID: loser.setID, repID: loser.repID, reason: .slowerDuplicate))
                    if v > old.velocity { best[s.load] = p }
                } else { best[s.load] = p }
            }
        }
        guard !best.isEmpty else { return reject(.noEligibleSets) }

        // 3　从最重向轻回扫。
        var kept: [ProfilePoint] = []
        for p in best.values.sorted(by: { $0.load > $1.load }) {
            if let heavier = kept.last, p.velocity <= heavier.velocity + 0.02 + Tolerance.value {
                out.excluded.append(.init(setID: p.setID, repID: p.repID, reason: .nonMonotonic))
            } else { kept.append(p) }
        }
        out.points = kept
        let heaviest = kept[0].load, lightest = kept.last!.load
        let planned = best.keys.max()!.grams - best.keys.min()!.grams
        out.suggestsLighterLoad = 10 * planned < 3 * best.keys.max()!.grams
        out.spanKg = Load(grams: heaviest.grams - lightest.grams).kilograms

        // 4、5　点数与跨度。
        guard kept.count >= 3 else { return reject(.tooFewLoads) }
        guard LoadVelocityEngine.spanIsEnough(minimum: lightest, maximum: heaviest) else { return reject(.insufficientSpan) }

        // 6　拟合。
        let xs = kept.map(\.load.kilograms), vs = kept.map(\.velocity), n = Double(kept.count)
        let mx = xs.reduce(0, +) / n, my = vs.reduce(0, +) / n
        let sxx = xs.reduce(0) { $0 + ($1 - mx) * ($1 - mx) }
        let syy = vs.reduce(0) { $0 + ($1 - my) * ($1 - my) }
        let sxy = zip(xs, vs).reduce(0) { $0 + ($1.0 - mx) * ($1.1 - my) }
        guard sxx > 0, syy > 0 else { return reject(.degenerate) }
        let slope = sxy / sxx, intercept = my - slope * mx
        let sse = zip(xs, vs).reduce(0) { let e = $1.1 - slope * $1.0 - intercept; return $0 + e * e }
        let r2 = 1 - sse / syy
        guard slope.isFinite, intercept.isFinite, r2.isFinite else { return reject(.degenerate) }
        out.line = ProfileLine(slope: slope, intercept: intercept, r2: r2)
        guard r2 >= 0.80 - Tolerance.value else { return reject(.poorFit) }
        guard slope >= slopeRange.lowerBound - Tolerance.value, slope <= slopeRange.upperBound + Tolerance.value else { return reject(.badSlope) }

        // 7　MVT 与外推。区间上端的 MVT 给出估值下限。
        guard let mvt, mvt.metric == metric, mvt.low.isFinite, mvt.high.isFinite, mvt.low > 0, mvt.high >= mvt.low else { return reject(.missingMVT) }
        let high = (mvt.low - intercept) / slope, low = (mvt.high - intercept) / slope
        out.rawEstimatesKg = mvt.high > mvt.low ? [low, high] : [high]
        guard high.isFinite, high > 0, low.isFinite, low > 0 else { return reject(.badEstimate) }
        let done = sets.filter { $0.isConfirmed && $0.isSuccessful }.map(\.load).max()!.kilograms
        guard high >= done - Tolerance.value else { return reject(.belowCompletedLoad) }
        guard high < 1.6 * heaviest.kilograms - Tolerance.value else { return reject(.extrapolationLimit) }
        let clipped = low < done - Tolerance.value
        out.estimate = ProfileEstimate(lowKg: clipped ? done : low, highKg: high, grade: mvt.grade, isLowClipped: clipped, mvt: mvt)
        return out
    }
}
