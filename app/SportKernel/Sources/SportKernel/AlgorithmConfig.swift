import Foundation

public let standardGravity = 9.80665

/// 结算链与分段的全部门槛。任何改动都要换版本号并重跑回归（技术规范 §2.1）。
public struct AlgorithmConfig: Codable, Sendable, Equatable {
    public var version = "vbt-1.7.0"

    // 结算网格与滤波
    public var gridHz = 60
    public var tailFrames = 5
    public var padFrames = 12

    // 起止阈值口径
    public var velocityThreshold = 0.04
    public var startSearchSeconds = 0.5
    public var minimumLeadSeconds = 10.0 / 60.0
    public var segmentWarmupSeconds = 0.150

    // 推进判定
    public var lowSpeedPeak = 0.50
    public var peakProminence = 0.05
    public var minimumBand = 0.5
    public var bandMultiplier = 4.0
    public var maximumPositionNoise = 0.001
    public var minimumResidualSamples = 15

    // 实时分段
    public var stillSpeed = 0.04
    public var stillSeconds = 0.300
    public var moveSpeed = 0.05
    public var moveSeconds = 0.060
    public var endHoldSeconds = 0.050
    public var walkDisplacement = 0.20
    public var walkSpeed = 0.08
    public var walkSeconds = 0.100
    public var topFraction = 0.85
    public var returnFraction = 0.20

    // 追踪与缺口
    public var trustConfidence = 0.50
    public var lockLossSeconds = 0.5
    public var predictionSeconds = 0.100
    public var maximumInterpolatedGap = 0.050

    // 疑似换组
    public var boundaryPromptSeconds = 60.0
    public var boundaryStopSeconds = 30.0

    public init() {}

    public static let current = AlgorithmConfig()
}

/// 秒数在 1e-12、同单位物理量在 1e-9 内视为相等（技术规范“边界计算”）。
enum Tolerance {
    static let time = 1e-12
    static let value = 1e-9
}
