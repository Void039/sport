import Foundation

public enum TimingVerdict: String, Sendable, Codable {
    /// 240 fps 档原始采样，可出正式跳跃成绩，也可用于杠铃测速。
    case highSpeed
    /// 60 或 120 fps 档，可用于杠铃测速，不能出 240 fps 跳跃成绩。
    case barbellOnly
    /// 只供查看和粗标。
    case timeUnverified

    public var explanation: String {
        switch self {
        case .highSpeed: "240 fps 原始画面，可以出正式成绩"
        case .barbellOnly: "帧率低于 240 fps，不能出正式跳跃成绩。请导入慢动作原片"
        case .timeUnverified: "无法确认真实拍摄速度，只能查看。请从相册重新导入未编辑的原片"
        }
    }
}

public struct MediaTimingReport: Sendable, Codable, Equatable {
    public var frameCount: Int
    public var medianInterval: Double
    public var tier: FrameRateTier?
    /// 间隔超过标称周期 1.5 倍的位置（后一帧的序号）。
    public var gapFrames: [Int]
    public var verdict: TimingVerdict

    /// - Parameter hasTimeRemap: 轨道含变速映射（慢动作编辑、合成导出）且无法反查原始采样。
    public init(timeline: Timeline, hasTimeRemap: Bool) {
        let n = timeline.ticks.count
        frameCount = n
        guard n >= 3 else {
            medianInterval = 0; tier = nil; gapFrames = []; verdict = .timeUnverified
            return
        }
        let d = (1..<n).map { Double(timeline.ticks[$0] - timeline.ticks[$0 - 1]) / Double(timeline.timescale) }
        medianInterval = Stats.median(d)
        tier = FrameRateTier.classify(medianInterval: medianInterval)
        let limit = 1.5 * medianInterval
        gapFrames = d.indices.filter { d[$0] > limit }.map { $0 + 1 }
        if hasTimeRemap || tier == nil { verdict = .timeUnverified } else { verdict = tier == .fps240 ? .highSpeed : .barbellOnly }
    }
}
