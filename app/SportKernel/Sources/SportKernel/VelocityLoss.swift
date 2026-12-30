import Foundation

public enum VelocityMetric: String, Sendable, Codable, CaseIterable { case mcv = "MCV", mpv = "MPV" }

/// 逐次速度衰减。只看截至当前的最快有效值，首次达到阈值只提示一次。
public struct VelocityLossTracker: Sendable {
    public let threshold: Double?
    public private(set) var best = 0.0
    public private(set) var last: Double?
    public private(set) var maximum: Double?
    public private(set) var hasTriggered = false

    public init(thresholdPercent: Double?, alreadyTriggered: Bool = false) {
        hasTriggered = alreadyTriggered
        threshold = thresholdPercent.flatMap { $0 > 0 && $0 <= 100 ? $0 : nil }
    }

    /// 返回该次 VL（百分比）和是否首次达到阈值。无有效速度时跳过，不推进最佳值。
    public mutating func add(_ velocity: Double?) -> (loss: Double?, reached: Bool) {
        guard let v = velocity, v.isFinite, v > 0 else { return (nil, false) }
        best = max(best, v)
        let loss = 100 * (1 - v / best)
        last = loss
        maximum = max(maximum ?? 0, loss)
        guard let threshold, !hasTriggered, loss >= threshold - Tolerance.value else { return (loss, false) }
        hasTriggered = true
        return (loss, true)
    }

    public static func losses(_ velocities: [Double?]) -> (each: [Double?], last: Double?, maximum: Double?) {
        var t = VelocityLossTracker(thresholdPercent: nil)
        let each = velocities.map { t.add($0).loss }
        return (each, t.last, t.maximum)
    }
}
