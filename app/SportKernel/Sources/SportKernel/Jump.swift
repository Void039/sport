import Foundation

public enum JumpProtocol: String, Sendable, Codable, CaseIterable {
    case cmj = "CMJ", sj = "SJ", dj = "DJ"
    public static let version = "jump-1.7.0"
    public var requiresTouchdown: Bool { self == .dj }
    public var primaryUnit: String { self == .dj ? "m/s" : "m" }
}

/// 接触状态变化：由相邻两帧确定，事件时间取两帧呈现时间的中点。
public struct ContactEvent: Sendable, Codable, Equatable {
    public enum Origin: String, Sendable, Codable { case manual, automatic }
    public var beforeFrame: Int
    public var afterFrame: Int
    public var beforeTick: Int64
    public var afterTick: Int64
    public var timescale: Int32
    public var origin: Origin

    public init?(afterFrame: Int, timeline: Timeline, origin: Origin = .manual) {
        guard afterFrame >= 1, afterFrame < timeline.ticks.count else { return nil }
        beforeFrame = afterFrame - 1
        self.afterFrame = afterFrame
        beforeTick = timeline.ticks[beforeFrame]
        afterTick = timeline.ticks[afterFrame]
        timescale = timeline.timescale
        self.origin = origin
    }

    public var seconds: Double { (Double(beforeTick) + Double(afterTick)) / 2 / Double(timescale) }
    /// 两帧间隔超过标称周期的 1.5 倍时不能作为有效高速事件。
    public func crossesGap(nominalPeriod: Double) -> Bool {
        Double(afterTick - beforeTick) / Double(timescale) > 1.5 * nominalPeriod
    }
}

public enum TrialIssue: String, Sendable, Codable, CaseIterable {
    case missingEvent, wrongOrder, outsideInterval, samplingGap, sourceNotHighSpeed, postureQuestionable, missingBoxHeight, implausible
    public var explanation: String {
        switch self {
        case .missingEvent: "事件没有标全"
        case .wrongOrder: "事件顺序不对"
        case .outsideInterval: "事件落在这一跳的区间之外"
        case .samplingGap: "事件附近有丢帧，请复核"
        case .sourceNotHighSpeed: "素材不是 240 fps 原片，不能出正式成绩"
        case .postureQuestionable: "起落姿态不可比，已标为待复核"
        case .missingBoxHeight: "跳深需要填写跳箱高度"
        case .implausible: "时长超出合理范围，请核对标记"
        }
    }
}

public struct JumpTrial: Sendable, Codable, Equatable, Identifiable {
    public var id: UUID
    public var assetID: UUID?
    /// 左闭右开区间，单位为素材刻度。
    public var startTick: Int64
    public var endTick: Int64
    public var touchdown: ContactEvent?
    public var takeoff: ContactEvent?
    public var landing: ContactEvent?
    public var isIncluded: Bool
    public var postureAccepted: Bool
    public var boxHeight: Double?
    public var extraLoad: Load

    public init(id: UUID = UUID(), assetID: UUID?, startTick: Int64, endTick: Int64, touchdown: ContactEvent? = nil, takeoff: ContactEvent? = nil,
                landing: ContactEvent? = nil, isIncluded: Bool = true, postureAccepted: Bool = true, boxHeight: Double? = nil, extraLoad: Load = Load(grams: 0)) {
        self.id = id
        self.assetID = assetID
        self.startTick = startTick
        self.endTick = endTick
        self.touchdown = touchdown
        self.takeoff = takeoff
        self.landing = landing
        self.isIncluded = isIncluded
        self.postureAccepted = postureAccepted
        self.boxHeight = boxHeight
        self.extraLoad = extraLoad
    }

    /// 同一素材内的两个区间是否重叠。首尾相接不算。
    public func overlaps(_ other: JumpTrial) -> Bool {
        assetID != nil && assetID == other.assetID && startTick < other.endTick && other.startTick < endTick
    }
}

public struct JumpResult: Sendable, Codable, Equatable {
    public var flightTime: Double?
    public var height: Double?
    public var contactTime: Double?
    public var rsi: Double?
    /// 滞空与触地之比，只作详情。
    public var flightContactRatio: Double?
    public var issues: [TrialIssue]
    public var isValid: Bool { issues.isEmpty && height != nil }
}

public struct JumpSummary: Sendable, Codable, Equatable {
    public var validCount: Int
    /// CMJ、SJ 为最高跳高（m），DJ 为最高 RSI（m/s）。没有有效试跳时为空。
    public var primaryScore: Double?
    public var mean: Double?
    public var bestTrialID: UUID?
    public var unit: String
}

public struct JumpEngine: Sendable {
    public var kind: JumpProtocol
    public init(_ kind: JumpProtocol) { self.kind = kind }

    public func evaluate(_ t: JumpTrial, media: MediaTimingReport?) -> JumpResult {
        var r = JumpResult(issues: [])
        // 没有时间轴报告等同于无法核实，不能当作合格。
        if media?.verdict != .highSpeed { r.issues.append(.sourceNotHighSpeed) }
        if !t.postureAccepted { r.issues.append(.postureQuestionable) }
        if kind == .dj, (t.boxHeight ?? 0) <= 0 { r.issues.append(.missingBoxHeight) }
        guard let to = t.takeoff, let ld = t.landing, kind != .dj || t.touchdown != nil else {
            r.issues.append(.missingEvent)
            return r
        }
        let events = [kind == .dj ? t.touchdown : nil, to, ld].compactMap { $0 }
        for (a, b) in zip(events, events.dropFirst()) where a.afterFrame >= b.afterFrame || a.seconds >= b.seconds {
            r.issues.append(.wrongOrder)
            return r
        }
        // 区间左闭右开。连续跳相接时允许落地落在右端点上。
        let inside = events.allSatisfy { $0.beforeTick >= t.startTick && $0.afterTick <= t.endTick }
        if !inside { r.issues.append(.outsideInterval); return r }
        if let media, media.medianInterval > 0, events.contains(where: { $0.crossesGap(nominalPeriod: media.medianInterval) }) {
            r.issues.append(.samplingGap)
        }
        let flight = ld.seconds - to.seconds
        let height = standardGravity * flight * flight / 8
        r.flightTime = flight
        r.height = height
        if flight > 1.2 || flight < 0.05 { r.issues.append(.implausible) }
        if kind == .dj, let td = t.touchdown {
            let contact = to.seconds - td.seconds
            guard contact > 0 else { r.issues.append(.wrongOrder); return r }
            r.contactTime = contact
            r.rsi = height / contact
            r.flightContactRatio = flight / contact
        }
        return r
    }

    /// 只聚合已纳入且有效的试跳。同分取顺序较早者。
    public func summarize(_ trials: [(trial: JumpTrial, result: JumpResult)]) -> JumpSummary {
        var out = JumpSummary(validCount: 0, primaryScore: nil, mean: nil, bestTrialID: nil, unit: kind.primaryUnit)
        var sum = 0.0
        for (t, r) in trials where t.isIncluded && r.isValid {
            guard let score = kind == .dj ? r.rsi : r.height else { continue }
            out.validCount += 1
            sum += score
            if out.primaryScore == nil || score > out.primaryScore! { out.primaryScore = score; out.bestTrialID = t.id }
        }
        if out.validCount > 0 { out.mean = sum / Double(out.validCount) }
        return out
    }
}
