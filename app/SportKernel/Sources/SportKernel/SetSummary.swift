import Foundation

/// 组指标。全部由有效单次重算，不另存第二份真值。
public struct SetSummary: Sendable, Equatable {
    public var countedReps: Int
    public var incompleteReps: Int
    public var bestMCV: Double?
    public var bestMPV: Double?
    public var velocityLosses: [Double?]
    public var lastVelocityLoss: Double?
    public var maximumVelocityLoss: Double?

    public init(reps: [RepResult], lossMetric: VelocityMetric) {
        let active = reps.filter { $0.exclusion == nil }
        countedReps = active.filter(\.isCounted).count
        incompleteReps = active.count - countedReps
        bestMCV = active.compactMap { $0.velocity(.mcv) }.max()
        bestMPV = active.compactMap { $0.velocity(.mpv) }.max()
        let l = VelocityLossTracker.losses(reps.map { $0.velocity(lossMetric) })
        velocityLosses = l.each
        lastVelocityLoss = l.last
        maximumVelocityLoss = l.maximum
    }
}

/// 人工纠错。只做逻辑标记，不丢弃自动结果。
public enum RepEditing {
    /// 从某一动作起，其后全部不属于本组。
    public static func excludeFrom(_ id: UUID, in reps: [RepResult]) -> [RepResult] {
        guard let k = reps.firstIndex(where: { $0.id == id }) else { return reps }
        return reps.enumerated().map { i, r in
            guard i >= k, r.exclusion == nil else { return r }
            var r = r
            r.exclusion = .outsideSet
            r.isManuallyEdited = true
            return r
        }
    }
    public static func setDeleted(_ deleted: Bool, _ id: UUID, in reps: [RepResult]) -> [RepResult] {
        reps.map { r in
            guard r.id == id else { return r }
            var r = r
            r.exclusion = deleted ? .deletedByUser : nil
            r.isManuallyEdited = true
            return r
        }
    }
    /// 合并相邻两次。原来的两条保留为“已合并”，新结果从原始轨迹重算。
    public static func merge(_ a: UUID, with b: UUID, in reps: [RepResult], analyzer: TraceAnalyzer, order: MovementOrder) -> [RepResult] {
        guard let i = reps.firstIndex(where: { $0.id == a }), let j = reps.firstIndex(where: { $0.id == b }), i < j,
              let from = reps[i].movementStart, let to = reps[j].coarseEnd, to > from else { return reps }
        var out = reps
        for k in [i, j] { out[k].exclusion = .merged; out[k].isManuallyEdited = true }
        out.insert(analyzer.resettle(roughly: from...(to + 0.05), order: order), at: j + 1)
        return out
    }
    /// 按时间插入补回的动作。没有时间锚点的纯计次放在末尾。
    public static func insert(_ rep: RepResult, in reps: [RepResult]) -> [RepResult] {
        guard let t = rep.movementStart else { return reps + [rep] }
        let k = reps.firstIndex { ($0.movementStart ?? .infinity) > t } ?? reps.count
        var out = reps
        out.insert(rep, at: k)
        return out
    }
    /// 与已有计入动作的向心区间重叠时，需要用户先处理。
    public static func conflicts(_ rep: RepResult, in reps: [RepResult]) -> [UUID] {
        guard let s = rep.settlement else { return [] }
        return reps.filter { $0.id != rep.id && $0.exclusion == nil }.compactMap { r in
            guard let o = r.settlement, o.start < s.end, s.start < o.end else { return nil }
            return r.id
        }
    }
}

/// 起止口径对比：阈值口径与“速度从零到零”口径，只供原型实测（验收计划 §2.1 第 4 项）。
public struct BoundaryComparison: Sendable, Equatable {
    public var thresholdMCV: Double
    public var zeroToZeroMCV: Double
    public var differencePercent: Double { 100 * (thresholdMCV / zeroToZeroMCV - 1) }

    public init?(rep: RepResult, analyzer: TraceAnalyzer) {
        guard let s = rep.settlement, let mcv = s.mcv,
              let seg = analyzer.segments.first(where: { analyzer.times[$0.range.lowerBound] <= s.start && s.end <= analyzer.times[$0.range.upperBound - 1] }) else { return nil }
        let ts = analyzer.times[seg.range], ys = analyzer.heights[seg.range], hz = analyzer.config.gridHz
        let last = Int((min(ts.last!, s.end + 0.6) * Double(hz)).rounded(.down))
        guard let w = GridResampler(tier: analyzer.tier, gridHz: hz).window(times: ts, values: ys, lastIndex: last),
              let yf = SignalChain.zeroPhaseLowpass(w.y) else { return nil }
        let v = SignalChain.velocity(yf, step: 1 / Double(hz)), step = 1 / Double(hz)
        func zero(_ i: Int) -> Double { w.time(i) + step * (0 - v[i]) / (v[i + 1] - v[i]) }
        var a: Double?, b: Double?
        for i in 1..<(yf.count - 2) {
            let t = w.time(i)
            if t <= s.start, s.start - t <= 0.5, v[i] <= 0, v[i + 1] > 0 { a = zero(i) }
            if b == nil, t >= s.end - step, t - s.end <= 0.5, v[i] > 0, v[i + 1] <= 0 { b = zero(i) }
        }
        guard let a, let b, b > a else { return nil }
        func at(_ t: Double) -> Double {
            let q = (t - w.time(0)) / step, i = min(yf.count - 2, max(0, Int(q)))
            return yf[i] + (q - Double(i)) * (yf[i + 1] - yf[i])
        }
        thresholdMCV = mcv
        zeroToZeroMCV = (at(b) - at(a)) / (b - a)
    }
}

public enum History {
    /// 同一动作同一变式最近 20 次有效动作的行程中位数。输入按时间从新到旧。
    public static func medianROM(_ recent: [Double]) -> Double? {
        let r = recent.prefix(20).filter { $0.isFinite && $0 > 0 }
        return r.isEmpty ? nil : Stats.median(Array(r))
    }
    /// 训练日，按训练时区。
    public static func day(_ date: Date, timeZone: TimeZone) -> String {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = timeZone
        let d = c.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", d.year!, d.month!, d.day!)
    }
}
