import Foundation

public enum TrackingState: UInt8, Sendable, Codable, CaseIterable {
    case measured = 0, predicted = 1, missing = 2, reacquired = 3
    /// 只有实测和确认重捕的帧可以进入结算。
    public var isTrusted: Bool { self == .measured || self == .reacquired }
}

public struct QualityFlags: OptionSet, Sendable, Codable, Hashable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    public static let lowConfidence = QualityFlags(rawValue: 1 << 0)
    public static let geometryRejected = QualityFlags(rawValue: 1 << 1)
    public static let noDetection = QualityFlags(rawValue: 1 << 2)
    public static let droppedFrame = QualityFlags(rawValue: 1 << 3)
    public static let cameraMoved = QualityFlags(rawValue: 1 << 4)
    public static let precheckOverride = QualityFlags(rawValue: 1 << 5)
    public static let underexposed = QualityFlags(rawValue: 1 << 6)
}

/// 一帧观察。预测和缺失也要记录，但不得带入可信的米制位置。
public struct TrackSample: Sendable, Equatable {
    public var time: SampleTime
    public var state: TrackingState
    public var pixelX: Double?
    public var pixelY: Double?
    /// 米制位置，x 向右，y 竖直向上。
    public var x: Double?
    public var y: Double?
    public var confidence: Double?
    /// 标定段序号。换段后不得跨段插值。
    public var calibration: Int
    public var flags: QualityFlags

    public init(time: SampleTime, state: TrackingState, pixelX: Double? = nil, pixelY: Double? = nil,
                x: Double? = nil, y: Double? = nil, confidence: Double? = nil, calibration: Int = 0, flags: QualityFlags = []) {
        self.time = time
        self.state = state
        self.pixelX = pixelX
        self.pixelY = pixelY
        self.x = x
        self.y = y
        self.confidence = confidence
        self.calibration = calibration
        self.flags = flags
    }
}

/// 可识别的帧率档。1000/1001 分数档归入同一名义档。
public enum FrameRateTier: Int, Sendable, Codable, CaseIterable {
    case fps60 = 60, fps120 = 120, fps240 = 240

    public static func classify(medianInterval: Double) -> FrameRateTier? {
        guard medianInterval > 0 else { return nil }
        return allCases.first { abs(1 / medianInterval / Double($0.rawValue) - 1) <= 0.02 }
    }
}

/// 缺口按名义帧周期取整后再与 50 ms 比较，避免 59.94 fps 下恰好 3 帧的缺口被误判超限。
struct GapRule: Sendable {
    let period: Double
    let limit: Double

    func isGap(_ dt: Double) -> Bool { dt > 1.5 * period }
    func isTooLong(_ dt: Double) -> Bool {
        (dt / period).rounded() * period > limit * 1.002 + Tolerance.time
    }
}

struct Gap: Sendable, Equatable {
    var start: Double
    var end: Double
    var tooLong: Bool
    func covers(_ t: Double) -> Bool { t > start - Tolerance.time && t < end + Tolerance.time }
    func overlaps(_ a: Double, _ b: Double) -> Bool { start < b && end > a }
}
