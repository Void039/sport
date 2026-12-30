import Foundation

public enum RepStatus: String, Sendable, Codable, CaseIterable {
    /// 有可信速度。
    case valid
    /// 计次成立，但速度留空，须复核。
    case needsReview
    /// 未到顶端就下放。次数由用户确认。
    case incomplete
    /// 纯计次或日志，没有速度。
    case countOnly
}

public enum RepSource: String, Sendable, Codable, CaseIterable { case automatic, manualRecut, countOnly, log }

public enum RepIssue: String, Sendable, Codable, CaseIterable {
    case trackingGap, gapAtKeyPhase, missingTail, shortLead, segmentWarmup, lockLost
    case noStartCrossing, noEndCrossing, invalidInterval, notEnoughSamples
    case uncertainPropulsion, positionNoise, lowSpeedAsMCV
    case mergedAfterResume, unsupportedFrameRate

    public var explanation: String {
        switch self {
        case .trackingGap: "动作期间追踪中断超过 50 毫秒"
        case .gapAtKeyPhase: "追踪缺口落在动作的起止、峰值或推进终点"
        case .missingTail: "动作结束后没有录到足够的画面"
        case .shortLead: "动作开始前的画面不足"
        case .segmentWarmup: "刚重新标定，滤波尚未稳定"
        case .lockLost: "动作途中跟丢杠铃片"
        case .noStartCrossing: "找不到动作起点"
        case .noEndCrossing: "找不到动作终点"
        case .invalidInterval: "动作区间不成立"
        case .notEnoughSamples: "样本太少"
        case .uncertainPropulsion: "推进段判定不确定，不给 MPV"
        case .positionNoise: "画面噪声过大，不给 MPV"
        case .lowSpeedAsMCV: "低速动作，MPV 按 MCV 口径"
        case .mergedAfterResume: "中途停顿后继续，已合并为一次"
        case .unsupportedFrameRate: "帧率无法用于自动测速"
        }
    }
}

public enum RepExclusion: String, Sendable, Codable, CaseIterable {
    case deletedByUser, outsideSet, merged
}

public struct RepResult: Sendable, Codable, Equatable, Identifiable {
    public var id: UUID
    public var source: RepSource
    public var status: RepStatus
    public var issues: [RepIssue]
    public var exclusion: RepExclusion?
    /// 相对整组首帧的秒数。纯计次时为空。
    public var movementStart: Double?
    public var coarseStart: Double?
    public var coarseEnd: Double?
    public var bottomPause: Double?
    public var settlement: Settlement?
    public var isManuallyEdited: Bool
    public var algorithmVersion: String

    public init(id: UUID = UUID(), source: RepSource, status: RepStatus, issues: [RepIssue] = [], exclusion: RepExclusion? = nil,
                movementStart: Double? = nil, coarseStart: Double? = nil, coarseEnd: Double? = nil, bottomPause: Double? = nil,
                settlement: Settlement? = nil, isManuallyEdited: Bool = false, algorithmVersion: String = AlgorithmConfig.current.version) {
        self.id = id
        self.source = source
        self.status = status
        self.issues = issues
        self.exclusion = exclusion
        self.movementStart = movementStart
        self.coarseStart = coarseStart
        self.coarseEnd = coarseEnd
        self.bottomPause = bottomPause
        self.settlement = settlement
        self.isManuallyEdited = isManuallyEdited
        self.algorithmVersion = algorithmVersion
    }

    public var isCounted: Bool { exclusion == nil && status != .incomplete }
    public var hasUsableVelocity: Bool { exclusion == nil && status == .valid }

    /// 指定口径的有效速度。MPV 不确定不影响 MCV。
    public func velocity(_ metric: VelocityMetric) -> Double? {
        guard hasUsableVelocity, let s = settlement else { return nil }
        return metric == .mcv ? s.mcv : s.mpv
    }
}
